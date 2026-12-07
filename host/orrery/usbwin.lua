-- USB devices on Windows without any library beyond Windows itself, through LuaJIT's FFI:
-- the registry (which driver, which serial port, which interface GUID a device has), SetupAPI
-- (the path of a device interface), WinUSB (control transfers to a device that has the WinUSB
-- driver), and serial ports (a USB CDC-ACM device has the serial driver that Windows provides).
--
--   local usb = require 'orrery.usbwin'
--   usb.instances(0x1209, 0x5BF0)       -> list of { key = registry key, id = instance id }
--   usb.port_name(0x1209, 0x0001)       -> "COM7" or nil
--   local h = usb.open_winusb(0x1209, 0x5BF0)
--   h:control(request_type, request, value, index, data_or_length)  -> string or bytes moved
--   h:descriptor(type, index, length)   -> string
--   h:close()
--   local p = usb.open_port("COM7")
--   p:write(s); p:read_some(ms) -> string; p:close()
local ffi = require 'ffi'
local bit = require 'bit'

ffi.cdef[[
typedef struct { uint32_t Data1; uint16_t Data2, Data3; uint8_t Data4[8]; } ORRERY_GUID;
typedef struct { uint32_t cbSize; ORRERY_GUID InterfaceClassGuid; uint32_t Flags; uintptr_t Reserved; } ORRERY_SP_DEVICE_INTERFACE_DATA;
typedef struct { uint32_t ReadIntervalTimeout, ReadTotalTimeoutMultiplier, ReadTotalTimeoutConstant,
                 WriteTotalTimeoutMultiplier, WriteTotalTimeoutConstant; } ORRERY_COMMTIMEOUTS;
long RegOpenKeyExA(void *key, const char *sub, uint32_t options, uint32_t sam, void **result);
long RegEnumKeyExA(void *key, uint32_t index, char *name, uint32_t *name_len, uint32_t *reserved, char *cls, uint32_t *cls_len, void *time);
long RegGetValueA(void *key, const char *sub, const char *value, uint32_t flags, uint32_t *type, void *data, uint32_t *size);
long RegCloseKey(void *key);
void *SetupDiGetClassDevsA(const ORRERY_GUID *guid, const char *enumerator, void *parent, uint32_t flags);
int  SetupDiEnumDeviceInterfaces(void *set, void *info, const ORRERY_GUID *guid, uint32_t index, ORRERY_SP_DEVICE_INTERFACE_DATA *data);
int  SetupDiGetDeviceInterfaceDetailA(void *set, ORRERY_SP_DEVICE_INTERFACE_DATA *data, void *detail, uint32_t size, uint32_t *required, void *info);
int  SetupDiDestroyDeviceInfoList(void *set);
void *CreateFileA(const char *name, uint32_t access, uint32_t share, void *security, uint32_t disposition, uint32_t flags, void *tmpl);
int  CloseHandle(void *h);
int  ReadFile(void *h, void *buf, uint32_t n, uint32_t *got, void *overlapped);
int  WriteFile(void *h, const void *buf, uint32_t n, uint32_t *put, void *overlapped);
int  SetCommTimeouts(void *h, ORRERY_COMMTIMEOUTS *t);
int  PurgeComm(void *h, uint32_t flags);
uint32_t GetLastError(void);
int  WinUsb_Initialize(void *device, void **iface);
int  WinUsb_Free(void *iface);
int  WinUsb_ControlTransfer(void *iface, uint64_t setup, uint8_t *buf, uint32_t len, uint32_t *moved, void *overlapped);
int  WinUsb_GetDescriptor(void *iface, uint8_t type, uint8_t index, uint16_t lang, uint8_t *buf, uint32_t len, uint32_t *moved);
int  WinUsb_SetPipePolicy(void *iface, uint8_t pipe, uint32_t policy, uint32_t len, void *value);
]]

local M = {}
local advapi, setupapi, winusb
local function libs()
  advapi = advapi or ffi.load('advapi32')
  setupapi = setupapi or ffi.load('setupapi')
  winusb = winusb or ffi.load('winusb')
end

local HKLM = ffi.cast('void *', ffi.cast('intptr_t', -2147483646))     -- (LONG) 0x80000002
local KEY_READ, RRF_RT_REG_SZ, RRF_RT_REG_MULTI_SZ = 0x20019, 0x2, 0x20
local INVALID = ffi.cast('void *', ffi.cast('intptr_t', -1))

-- ---------------- registry ----------------
local function subkeys(path)
  libs()
  local key = ffi.new('void *[1]')
  if advapi.RegOpenKeyExA(HKLM, path, 0, KEY_READ, key) ~= 0 then return {} end
  local t, name, len = {}, ffi.new('char[256]'), ffi.new('uint32_t[1]')
  local i = 0
  while true do
    len[0] = 256
    if advapi.RegEnumKeyExA(key[0], i, name, len, nil, nil, nil, nil) ~= 0 then break end
    t[#t + 1] = ffi.string(name, len[0]); i = i + 1
  end
  advapi.RegCloseKey(key[0])
  return t
end
local function reg_string(path, value, multi)
  libs()
  local size = ffi.new('uint32_t[1]', 1024)
  local buf = ffi.new('char[1024]')
  if advapi.RegGetValueA(HKLM, path, value, multi and RRF_RT_REG_MULTI_SZ or RRF_RT_REG_SZ, nil, buf, size) ~= 0 then return nil end
  return ffi.string(buf)                 -- the first string of a multi-string
end

local ENUM_USB = 'SYSTEM\\CurrentControlSet\\Enum\\USB\\'
local function vidpid(vid, pid) return string.format('VID_%04X&PID_%04X', vid, pid) end

-- The registry keys of the instances of a device, including the interfaces of a composite device
-- (…&MI_00). Windows keeps keys of devices that were plugged in before, present or not.
function M.instances(vid, pid)
  local t = {}
  for _, dev in ipairs(subkeys('SYSTEM\\CurrentControlSet\\Enum\\USB')) do
    if dev:upper():sub(1, 17) == vidpid(vid, pid) then
      for _, inst in ipairs(subkeys(ENUM_USB .. dev)) do t[#t + 1] = { key = ENUM_USB .. dev .. '\\' .. inst, id = 'USB\\' .. dev .. '\\' .. inst } end
    end
  end
  return t
end

-- The COM port of a USB serial device, from its registry key. A device that was plugged in on
-- another port before has several keys; the caller tries each name.
function M.port_names(vid, pid)
  local t = {}
  for _, i in ipairs(M.instances(vid, pid)) do
    local name = reg_string(i.key .. '\\Device Parameters', 'PortName')
    if name then t[#t + 1] = name end
  end
  return t
end

-- ---------------- WinUSB ----------------
local function parse_guid(s)
  local a, b, c, d, e = s:match('{?(%x+)%-(%x+)%-(%x+)%-(%x+)%-(%x+)}?')
  if not a then return nil end
  local g = ffi.new('ORRERY_GUID')
  g.Data1, g.Data2, g.Data3 = tonumber(a, 16), tonumber(b, 16), tonumber(c, 16)
  local rest = d .. e
  for k = 0, 7 do g.Data4[k] = tonumber(rest:sub(2 * k + 1, 2 * k + 2), 16) end
  return g
end

-- The paths of the present devices that have the interface GUID `guid`.
local function interface_paths(g)
  libs()
  local DIGCF_PRESENT, DIGCF_DEVICEINTERFACE = 0x2, 0x10
  local set = setupapi.SetupDiGetClassDevsA(g, nil, nil, DIGCF_PRESENT + DIGCF_DEVICEINTERFACE)
  if set == INVALID then return {} end
  local t, data = {}, ffi.new('ORRERY_SP_DEVICE_INTERFACE_DATA')
  data.cbSize = ffi.sizeof(data)
  local i = 0
  while setupapi.SetupDiEnumDeviceInterfaces(set, nil, g, i, data) ~= 0 do
    local need = ffi.new('uint32_t[1]')
    setupapi.SetupDiGetDeviceInterfaceDetailA(set, data, nil, 0, need, nil)
    local buf = ffi.new('uint8_t[?]', need[0])
    ffi.cast('uint32_t *', buf)[0] = ffi.abi('64bit') and 8 or 5        -- cbSize of SP_DEVICE_INTERFACE_DETAIL_DATA_A
    if setupapi.SetupDiGetDeviceInterfaceDetailA(set, data, buf, need[0], nil, nil) ~= 0 then
      t[#t + 1] = ffi.string(buf + 4)
    end
    i = i + 1
  end
  setupapi.SetupDiDestroyDeviceInfoList(set)
  return t
end

local Win = {}
Win.__index = Win

-- Opens the present device vid:pid that has the WinUSB driver. Returns nil and a reason if
-- there is none.
function M.open_winusb(vid, pid)
  libs()
  local want = vidpid(vid, pid):lower()
  for _, i in ipairs(M.instances(vid, pid)) do
    -- the interface GUID that WinUSB registered, or else the generic interface of every USB
    -- device, whose path WinUSB opens as well when it is the device's driver
    local gs = reg_string(i.key .. '\\Device Parameters', 'DeviceInterfaceGUIDs', true) or reg_string(i.key .. '\\Device Parameters', 'DeviceInterfaceGUID')
              or '{A5DCBF10-6530-11D2-901F-00C04FB951ED}'
    local g = gs and parse_guid(gs)
    if g then
      for _, path in ipairs(interface_paths(g)) do
        if path:lower():find(want, 1, true) then
          local GENERIC_RW, SHARE_RW, OPEN_EXISTING, OVERLAPPED = 0xC0000000, 0x3, 3, 0x40000000
          local h = ffi.C.CreateFileA(path, GENERIC_RW, SHARE_RW, nil, OPEN_EXISTING, OVERLAPPED, nil)
          if h ~= INVALID then
            local iface = ffi.new('void *[1]')
            if winusb.WinUsb_Initialize(h, iface) ~= 0 then
              return setmetatable({ file = h, iface = iface[0], path = path }, Win)
            end
            ffi.C.CloseHandle(h)
            return nil, 'WinUsb_Initialize failed (error ' .. ffi.C.GetLastError() .. ')'
          end
        end
      end
    end
  end
  return nil, string.format('no USB device %04X:%04X with the WinUSB driver is present', vid, pid)
end

-- A control transfer. `data` is a string to send, or a number of bytes to receive. Returns the
-- received bytes as a string, or the number of bytes sent; nil and the Windows error on failure.
function Win:control(request_type, request, value, index, data)
  local len = type(data) == 'string' and #data or (data or 0)
  local buf = ffi.new('uint8_t[?]', math.max(len, 1))
  if type(data) == 'string' then ffi.copy(buf, data, len) end
  -- the 8-byte setup packet, passed by value like a 64-bit integer
  local setup = ffi.new('uint64_t', request_type) + ffi.new('uint64_t', request) * 0x100 + ffi.new('uint64_t', value) * 0x10000
              + ffi.new('uint64_t', index) * 0x100000000ULL + ffi.new('uint64_t', len) * 0x1000000000000ULL
  local moved = ffi.new('uint32_t[1]')
  if winusb.WinUsb_ControlTransfer(self.iface, setup, buf, len, moved, nil) == 0 then return nil, ffi.C.GetLastError() end
  if type(data) == 'string' then return moved[0] end
  return ffi.string(buf, moved[0])
end

function Win:descriptor(dtype, index, length)
  local buf, moved = ffi.new('uint8_t[?]', length), ffi.new('uint32_t[1]')
  if winusb.WinUsb_GetDescriptor(self.iface, dtype, index, 0, buf, length, moved) == 0 then return nil, ffi.C.GetLastError() end
  return ffi.string(buf, moved[0])
end

function Win:close()
  if self.iface then winusb.WinUsb_Free(self.iface); self.iface = nil end
  if self.file then ffi.C.CloseHandle(self.file); self.file = nil end
end

-- ---------------- serial ports ----------------
local Port = {}
Port.__index = Port

function M.open_port(name)
  local GENERIC_RW, OPEN_EXISTING = 0xC0000000, 3
  local h = ffi.C.CreateFileA('\\\\.\\' .. name, GENERIC_RW, 0, nil, OPEN_EXISTING, 0, nil)
  if h == INVALID then return nil, 'cannot open ' .. name .. ' (error ' .. ffi.C.GetLastError() .. ')' end
  local p = setmetatable({ h = h, name = name, buf = ffi.new('uint8_t[4096]'), n = ffi.new('uint32_t[1]') }, Port)
  p:timeouts(20)
  ffi.C.PurgeComm(h, 0xF)
  return p
end

-- ReadFile returns as soon as bytes are there, or after `ms` with none
function Port:timeouts(ms)
  local t = ffi.new('ORRERY_COMMTIMEOUTS')
  t.ReadIntervalTimeout, t.ReadTotalTimeoutMultiplier, t.ReadTotalTimeoutConstant = 0xFFFFFFFF, 0xFFFFFFFF, ms
  t.WriteTotalTimeoutMultiplier, t.WriteTotalTimeoutConstant = 0, 2000
  ffi.C.SetCommTimeouts(self.h, t)
  self.ms = ms
end

function Port:write(s)
  local put = self.n
  if ffi.C.WriteFile(self.h, s, #s, put, nil) == 0 or put[0] ~= #s then
    error(string.format('writing to %s failed (error %d)', self.name, ffi.C.GetLastError()), 0)
  end
end

function Port:read_some()
  if ffi.C.ReadFile(self.h, self.buf, 4096, self.n, nil) == 0 then
    error(string.format('reading from %s failed (error %d)', self.name, ffi.C.GetLastError()), 0)
  end
  return ffi.string(self.buf, self.n[0])
end

function Port:close()
  if self.h then ffi.C.CloseHandle(self.h); self.h = nil end
end

return M
