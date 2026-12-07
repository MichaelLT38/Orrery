-- Orrery front end (LÖVE 11). Start it with:  love app   (from the repository root)
function love.conf(t)
  t.identity = 'orrery'
  t.version = '11.5'
  t.window.title = 'Orrery'
  t.window.width, t.window.height = 1280, 800
  t.window.minwidth, t.window.minheight = 1100, 720
  t.window.resizable = true
  t.console = false
  -- unused parts of the engine stay unloaded
  t.modules.audio, t.modules.sound, t.modules.physics = false, false, false
  t.modules.joystick, t.modules.video, t.modules.touch = false, false, false
end
