---
group: species
---

# Species Forces

Each species attracts or repels each other species according to the
attraction matrix further down the panel. These controls scale and season
those rules.

- `forceStrength` — how strongly the matrix acts. At zero the species force
  is off entirely: particles of different species pass through each other,
  a crowd a gesture packs stays packed until something moves it, and every
  control that shapes the force dims until you bring it back.
  Interacts with: Crowding and the force shape (dims them at zero); Fluid
  (its close-range push is what stops overlap while Fluid is off); Time
  Scale; Force Weather, MIDI and audio (move it).
- `crowdingStrength` — crowding shapes clump texture: this slider weakens a
  dense crowd's own attraction. Past a crowding onset the pull fades further
  whatever this slider says, so crowds keep moving inside, though a strong
  pull or a gesture can still pack them tight. Repulsion never weakens.
  Dormant while the species force is off.
  Interacts with: Force Strength (dims it at zero); Interaction Radius
  (counts the crowd inside it); the attraction matrix (weakens only the
  pull).
- `ruleWildness` — how wild a freshly randomized rule set runs. It acts
  when you press New Rules, so the world answers at the next roll of the
  dice rather than immediately.
  Interacts with: New Rules only; the rules it rolls also drive Long
  Range.

After changing the strength or crowding, give the colonies a few seconds:
clusters re-form rather than snap into place.
