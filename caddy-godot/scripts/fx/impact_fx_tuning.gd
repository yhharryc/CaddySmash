class_name ImpactFxTuning
extends Resource
## Emphasis applied when a hit lands: freeze, slow motion, screen shake, VFX.
##
## Scaled by impact tier, so a scrape and a full-charge dash into someone do not
## read the same. All of this is on top of the mesh deformation in VehicleFeel.

@export_group("Master")
@export var enable_hit_stop: bool = true
@export var enable_screen_shake: bool = true
@export var enable_vfx: bool = true

@export_group("Car collision - two cars running into each other")
# These gate the car-on-car crash only. Swats, swing clashes and wall hits keep
# following the Master switches above, which still turn crashes off as well.
# The body squash a crash gives each car lives in the Feel tab, by the pulse.
## The shockwave ring and sparks where the cars met.
@export var collision_vfx: bool = true
## The freeze and slow-motion tail.
@export var collision_hit_stop: bool = true
@export var collision_screen_shake: bool = true

@export_group("Freeze - seconds of near-stopped time")
@export var light_freeze: float = 0.03
@export var medium_freeze: float = 0.06
@export var heavy_freeze: float = 0.11

@export_group("Slow motion - eased tail after the freeze")
@export var light_slow: float = 0.0
@export var medium_slow: float = 0.14
@export var heavy_slow: float = 0.3
## Time scale at the start of the tail. Eases back to 1 from here.
@export_range(0.05, 1.0) var slow_scale: float = 0.32

@export_group("Screen shake - trauma, squared before it is applied")
@export_range(0.0, 1.0) var light_trauma: float = 0.28
@export_range(0.0, 1.0) var medium_trauma: float = 0.55
@export_range(0.0, 1.0) var heavy_trauma: float = 0.9
## Trauma from scraping a wall, which should register but never dominate.
@export_range(0.0, 1.0) var wall_trauma_scale: float = 0.35

@export_group("Swing - the swat and the clash")
## A swing has no closing speed, so the deformation layer needs an equivalent
## one. Fed to VehicleFeel.play_impact exactly like a collision's normal speed,
## so it reads against impact_speed_for_max_pulse (12 m/s) like everything else.
@export var swing_pulse_speed: float = 9.0
## The attacker feels its own swat, far less than the car that took it.
@export_range(0.0, 1.0) var swing_attacker_pulse_scale: float = 0.3
## Multiplies the reaction tier's freeze, slow and trauma for a landed swat, so
## the swat can be dialled without touching the collision tables it borrows.
@export var swing_emphasis_scale: float = 1.0
## Weight of the beat when a swing bounces its car off a wall: lighter than
## landing on a car, since nothing was hurt, but enough to sell the rebound.
@export var swing_wall_emphasis_scale: float = 0.6
@export_group("Draw - two swings meeting")
## Its own beat rather than a scaled hit, so a draw never reads as a hit:
## a longer freeze than a light swat, a clank glint instead of the ring.
##
## Real seconds both cars and both slashes hold still before bouncing. The
## knockback starts underneath the freeze, so the bounce is what ends it.
@export var clash_freeze: float = 0.14
## Eased slow-motion tail after the freeze.
@export var clash_slow: float = 0.12
@export_range(0.0, 1.0) var clash_trauma: float = 0.5
## Width of the clank glint's long blades, in metres.
@export var clash_glint_size: float = 1.7
## Equivalent closing speed for the clash deformation, on both cars.
@export var clash_pulse_speed: float = 11.0
## A clash belongs to neither player, so its sparks are deliberately cold
## rather than taking either car's colour.
@export var clash_spark_color: Color = Color(0.82, 0.9, 1.0)

@export_group("Swing arc - the slash itself")
## The crescent drawn on every swing, hit or miss. Its rim is the move's reach
## and its span the move's cone, so it shows exactly what can be hit.
@export var enable_swing_arc: bool = true
## Leading edge of the slash. White reads on every floor and every player.
@export var swing_arc_color: Color = Color(1.0, 1.0, 1.0, 1.0)
## How far the trailing part leans toward the swinging player's colour, so a
## slash identifies its owner the way a drift trail does.
@export_range(0.0, 1.0) var swing_arc_player_tint: float = 0.35
## Opacity left behind once the leading edge has passed, relative to it.
@export_range(0.0, 1.0) var swing_arc_trail_alpha: float = 0.5
## Share of the span behind the leading edge that the fall-off runs over.
@export_range(0.05, 1.0) var swing_arc_trail: float = 0.5
## Blade depth at the middle of the crescent, in from the rim. Thin is the whole
## look: filled down toward the car it reads as a fan, not a strike.
@export var swing_arc_thickness: float = 0.85
## Opacity at the blade's inner edge relative to its rim, so the outside is a
## crisp bright edge and the inside dissolves.
@export_range(0.0, 1.0) var swing_arc_inner_alpha: float = 0.3
## The sweep runs across wind-up and live cone together, starting on the press
## so the swat answers instantly. Never shorter than this, so it stays legible.
@export var swing_arc_min_sweep: float = 0.1
## Fade once the sweep has finished.
@export var swing_arc_linger: float = 0.1
## Above the car's origin. 0 is body height, where a bumper-level swipe sits.
@export var swing_arc_height: float = 0.0
## Alternate the sweep direction swing to swing, so mashing reads as a flurry
## rather than the same slash replaying.
@export var swing_arc_alternate: bool = true

@export_group("VFX")
@export var spark_color: Color = Color(1.0, 0.85, 0.45)
@export var shockwave_color: Color = Color(1.0, 0.6, 0.3)
## Wall scrapes emit sparks but no shockwave, which is reserved for car-on-car.
@export var wall_sparks: bool = true
