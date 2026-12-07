# Style sheet for the Orrery manual

These rules apply to the manual, the README, the specifications and code comments.
`tools/prose_lint.lua` checks the mechanical ones on every build of the manual.

## Readers

Engineering students who are comfortable with mathematics and have written some hardware
description language. They are meeting neural-network accelerators for the first time.

- Give the derivation. Do not replace mathematics with an analogy.
- Tie every derivation to a decision in the hardware, and say which one.
- Use numbers from this project wherever a number helps. Numbers come from generated files
  (`manual/generated/`), never from memory.

## Sentences

- State the fact, give the number, say what follows from it.
- One idea per sentence. Prefer two short sentences to one with a colon or a semicolon in the middle.
- Use a colon only to introduce a list, an equation, a code listing or a quotation.
- Write full sentences with their articles and connecting words.
- Use the same word for the same thing throughout. Chosen terms are listed below.

## Patterns to avoid

| Pattern | Example | Write instead |
|---|---|---|
| Statement, colon, explanation | "That scarcity is the point: every decision shows up." | "Because the chip is small, every decision has a measurable effect." |
| Contrast for effect | "It ran out of wires, not gates." | "The design used 81 % of the cells and could not be routed." |
| Denying something nobody claimed | "This is not luck." | Say what it is. |
| Intensifiers and hedges | exactly, really, very, simply, just, quite, basically, actually, essentially, crucial, "in essence", "worth noting", "at its core" | Delete the word, or give the number. |
| Fashion words | delve, seamless, leverage | Say what is done. |
| Aphorisms at the end of a paragraph | "Count your DSPs." | End on the fact. |
| Rhetorical questions, including headings | "Why a power of two?" | "The power-of-two rescale" |
| Personified hardware | "what the chip taught us", "synthesis quietly built" | "The synthesis report shows..." |
| Announcing what comes next | "Here is the key idea." | Say the idea. |
| Em dashes and arrows in prose | | Commas, full stops, words. |

"Exact" and "exactly" are allowed for the technical sense: a sum is exact when no bits are lost.

## Terms

| Use | For |
|---|---|
| processing element (PE) | one multiplier with its accumulator |
| engine | a controller that drives the PEs for one kind of layer |
| platform | link, memories, sequencer and registers: everything that is not an engine |
| accumulator start value | the per-output word in PARAMS (bias plus rounding constant) |
| clock | one period of the 24 MHz clock; not "cycle" in prose |
| logic cell | one LUT4 with its flip-flop |
| board | the UPduino 3.0 |
| PC | the host computer |

## Structure

- A chapter opens with what the reader will be able to do at its end, in two or three sentences.
- Derivations are numbered equations. Results that the hardware depends on are stated as a boxed
  rule with a pointer to the module that implements them.
- A chapter ends with exercises. An exercise has a definite answer or a pass criterion.
- Figures and tables are numbered and referred to by number.
- "Lesson from the build" boxes report something that went wrong and what fixed it, with the
  measurement that showed it.
