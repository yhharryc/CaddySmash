class_name AttackTuning
extends Resource
## Which moves a car has and how the one button picks between them.
##
## Deadlock's melee shape: a tap is the light attack, holding the same button is
## the heavy. Only `light` is filled in by default -- `heavy` stays null until its
## numbers are designed, and a null heavy means holding does nothing beyond the
## light that already fired.

@export var enable_attack: bool = true

@export_group("Moves")
@export var light: AttackMove
## Leave null until the heavy is designed. VehicleAttack runs it through exactly
## the same state machine as light, so filling this in is the whole feature.
@export var heavy: AttackMove

@export_group("Targets")
## Cars are hit through their real collision box, rotated with them, so a swat
## lands exactly when the area touches the body. This grows that box on every
## side, for a more forgiving swat without changing what is drawn.
@export var hurtbox_padding: float = 0.0

@export_group("Clash")
## Two committed swings whose areas overlap are a draw: neither lands, both
## freeze, then each car bounces away from the point the areas met at.
## Boomerang Fu resolves melee this way.
@export var enable_swing_clash: bool = true
## Which tier's knockback table the mutual shove borrows, same idea as
## AttackMove.reaction_tier. Medium by default, so a clash pops harder than a
## light swat connecting. Read from whichever car's scan noticed the clash,
## which is identical while every car shares one tuning resource.
@export_enum("None", "Light", "Medium", "Heavy") var clash_reaction_tier: int = 2

@export_group("Hitstun")
## No new swing while this car is being shoved by a knockback (light hits,
## crashes, wall bounces, clashes). Getting hit already cancels a swing in
## progress; this stops one starting again until the shove ends.
@export var lock_during_knockback: bool = true
## No new swing while staggered, for its input lock (Combat tab, *_stagger_input_lock).
@export var lock_during_stagger: bool = true
# A press made during the lock is buffered like any other, so it still fires if
# the lock ends within Input Buffer Seconds of it.

@export_group("Trigger")
## Light fires on PRESS, so a swat costs no input latency. Holding past this is
## what asks for the heavy, which means a heavy is always preceded by its light.
## Moving light to release would fix that at the cost of making every swat this
## much later -- a call to make when the heavy's numbers exist, not before.
@export var hold_seconds_for_heavy: float = 0.22
## A press this long before the move frees up still fires, so mashing at the end
## of recovery does not silently drop inputs.
@export var input_buffer_seconds: float = 0.12
