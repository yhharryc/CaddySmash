class_name AttackMove
extends Resource
## One attack's numbers: where it reaches, how long it takes, what it does.
##
## Moves are data rather than code so a second one is a resource instead of a
## state machine. VehicleAttack reads whichever move the input picked and runs
## the same STARTUP -> ACTIVE -> RECOVERY shape over it, which is what makes the
## heavy attack a tuning job later rather than a rewrite.
##
## No Unreal ancestor: the brake-dash this replaced was mobility that won fights
## through the momentum contest, never a strike. See PORTING.md.

## Shown in the debug panel and the swing readout.
@export var display_name: String = "Light"

@export_group("Cone")
## Metres from the car's CENTRE, not its nose. The body is 2.3 m long, so 3.8
## reaches roughly 2.65 m past the bumper. A target is hit when its body --
## its real collision box -- touches the area, not just its centre.
@export var reach: float = 3.8
## Where the area starts, from the car's centre. 1.15 is the front bumper of a
## 2.3 m car, so the car's own body is not part of its swing. That matters for
## draws: an area reaching back to the centre would let a car swinging AWAY
## from someone right behind it draw instead of being hit.
@export var inner_reach: float = 1.15
## Half-width of the cone off the nose, so 60 gives a 120 degree sweep. Measured
## against the facing captured when the swing started, so turning mid-swing does
## not drag the hitbox around with it.
@export_range(5.0, 180.0) var half_angle_deg: float = 60.0
## 0 hits everything in the cone. 1 makes it single-target.
@export var max_targets: int = 0

@export_group("Timing")
## Wind-up before the cone goes live. Keep it short enough to feel like a swat.
@export var startup_seconds: float = 0.06
## How long the cone stays live. Every car in it is hit at most once per swing.
@export var active_seconds: float = 0.09
## Tail after the cone closes. Another swing cannot start during it.
@export var recovery_seconds: float = 0.14
## Added on top of recovery before the move is available again.
@export var cooldown_seconds: float = 0.32

@export_group("Damage")
## Against the default 1000 max_health, 50 is 20 clean swats to a kill.
@export var damage: float = 50.0
## Which tier's knockback and stagger tables the hit borrows from CombatTuning.
## Reusing them means a swat shoves exactly like a collision of that weight
## instead of introducing a second set of numbers to keep in sync.
@export_enum("None", "Light", "Medium", "Heavy") var reaction_tier: int = 1
@export var apply_knockback: bool = true
## Off for light, matching impact_default.tres where stagger_on_light is false.
@export var apply_stagger: bool = false

@export_group("Wall")
## A swing whose cone reaches a wall bounces the swinger off it, once per swing,
## and ends the swing there.
@export var wall_bounce: bool = true
## Which tier's knockback table the bounce borrows. Light is a nudge off the
## wall (6.2 m/s for 0.12 s); medium is a real rebound.
@export_enum("None", "Light", "Medium", "Heavy") var wall_bounce_tier: int = 1
