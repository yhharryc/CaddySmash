class_name CombatTuning
extends Resource
## Target-side combat config. Collapses three Unreal sources:
## UCaddyVehicleAttributeSet defaults (via ACaddyVehiclePawn), the tier tables in
## UCaddyVehicleKnockbackAbility, and the tier tables in UCaddyVehicleStaggerAbility.
##
## Knockback speeds converted from cm/s to m/s; durations and spins unchanged.

@export_group("Attributes")
## UE DefaultMaxHealth was 100; raised 10x for longer fights.
@export var max_health: float = 1000.0
## UE DefaultKnockbackResistance 0. Scales knockback speed by (1 - resistance).
@export_range(0.0, 0.95) var knockback_resistance: float = 0.0

@export_group("Knockback - Light")
## UE LightKnockback.OverrideSpeed 620 cm/s.
@export var light_knockback_speed: float = 6.2
## UE LightKnockback.OverrideDuration 0.12.
@export var light_knockback_duration: float = 0.12
## UE LightKnockback.CarryVelocityRatio 0.12.
@export var light_knockback_carry: float = 0.12

@export_group("Knockback - Medium")
## UE MediumKnockback.OverrideSpeed 950 cm/s.
@export var medium_knockback_speed: float = 9.5
## UE MediumKnockback.OverrideDuration 0.16.
@export var medium_knockback_duration: float = 0.16
## UE MediumKnockback.CarryVelocityRatio 0.16.
@export var medium_knockback_carry: float = 0.16

@export_group("Knockback - Heavy")
## UE HeavyKnockback.OverrideSpeed 1320 cm/s.
@export var heavy_knockback_speed: float = 13.2
## UE HeavyKnockback.OverrideDuration 0.22.
@export var heavy_knockback_duration: float = 0.22
## UE HeavyKnockback.CarryVelocityRatio 0.20.
@export var heavy_knockback_carry: float = 0.2

@export_group("Knockback - Collisions")
## Car-on-car bumps do not use the tier tables above for their shove: nearly
## every real collision scores HEAVY (9.8 m/s of closing speed is two cars at
## 5 m/s each), so the flat table shoved ~5 m whatever the speed. Instead the
## shove ramps with closing speed, from the floor values at `floor_at` to the
## max values at `full_at`. The tier tables still govern swats, clashes and
## wall bounces, and the tier still picks the carry and the stagger.
##
## Closing speed at or below which a bump gets the minimum shove.
@export var collision_knockback_floor_at: float = 3.0
## Closing speed that earns the full shove. Two cars at top speed (22 m/s)
## close at 44; one at top speed into a parked car closes at 22.
@export var collision_knockback_full_at: float = 28.0
@export var collision_knockback_min_speed: float = 3.0
## Down from the heavy tier's 13.2 m/s that every bump used to get.
@export var collision_knockback_max_speed: float = 10.0
@export var collision_knockback_min_duration: float = 0.12
## Down from the heavy tier's 0.4 s. Max shove is speed x duration, 2.8 m
## against the 5.3 m every bump used to get.
@export var collision_knockback_max_duration: float = 0.28

@export_group("Knockback - Attacker momentum")
## How much the attacker's direction of travel bends the launch, which is
## otherwise straight away from the attacker's centre. 0 is exactly that, and
## skips the blend entirely. Scaled by the attacker's speed against its top
## speed, so a slow nudge barely drags. At 0.35 a full-speed 90° sideswipe
## launches ~28° along the attacker's path. Applied before DI.
@export_range(0.0, 1.0) var knockback_momentum_blend: float = 0.35

@export_group("Knockback - Directional influence")
## Smash Bros-style DI. Holding the stick across the launch rotates it toward the
## stick by up to this many degrees; holding along it rotates nothing. Smash uses
## 18. 0 turns DI off.
@export_range(0.0, 90.0) var knockback_di_max_angle_deg: float = 18.0
## How far the stick must be pushed (0..1) before it counts as DI.
@export_range(0.0, 1.0) var knockback_di_dead_zone: float = 0.3
## Launch speed influence: holding away from the attacker launches up to this
## much farther, holding toward it this much shorter (0.15 = ±15%). 0 is pure
## Smash DI, which changes the angle only.
@export_range(0.0, 0.5) var knockback_di_speed_scale: float = 0.0

@export_group("Stagger - Light")
## UE LightTier.DurationSeconds 0.35.
@export var light_stagger_duration: float = 0.35
## UE LightTier.Spins 1. Cosmetic; consumed by the feel layer.
@export var light_stagger_spins: int = 1
## UE LightTier.InputLockSeconds 0.35.
@export var light_stagger_input_lock: float = 0.35

@export_group("Stagger - Medium")
## UE MediumTier.DurationSeconds 0.55.
@export var medium_stagger_duration: float = 0.55
## UE MediumTier.Spins 2.
@export var medium_stagger_spins: int = 2
## UE MediumTier.InputLockSeconds 0.55.
@export var medium_stagger_input_lock: float = 0.55

@export_group("Stagger - Heavy")
## UE HeavyTier.DurationSeconds 0.8.
@export var heavy_stagger_duration: float = 0.8
## UE HeavyTier.Spins 3.
@export var heavy_stagger_spins: int = 3
## UE HeavyTier.InputLockSeconds 0.8.
@export var heavy_stagger_input_lock: float = 0.8
