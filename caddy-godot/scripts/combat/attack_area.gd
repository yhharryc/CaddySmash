class_name AttackArea
extends RefCounted
## Flat 2D shapes for the swat, on the ground plane (world X, Z as Vector2 x, y).
##
## One home for the geometry so the hit scan, the draw check and the F4 overlay
## all test the same shapes:
##   - the attack area: an annular sector from the bumper out to the reach,
##     across the move's cone. It starts at the bumper rather than the car's
##     centre so the car's own body is not part of what it swings with.
##   - the hurtbox: the car's real collision box, rotated with it. Not a circle:
##     a car is 2.3 m long and 1.4 m wide, and a circle is wrong one way or the
##     other on every side.
##
## Overlap goes through Geometry2D.intersect_polygons, which clips exactly and
## works on integers internally, so a prediction rewind reaches the same answer.

## Points along each arc. 16 across 120 degrees sags under 1 cm from the true
## arc at 3.8 m, well inside anything a player could see.
const ARC_POINTS := 16
## Fallback body for a car with no BoxShape3D, matching vehicle.tscn.
const DEFAULT_BODY := Vector2(1.4, 2.3)


static func flat(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)


static func lift(point: Vector2, height: float) -> Vector3:
	return Vector3(point.x, height, point.y)


## The swing's area: from `inner` to `outer` metres off `origin`, `half_angle`
## radians either side of `direction`. Outer arc out, inner arc back, so the
## winding is consistent; an `inner` of zero collapses to the apex.
static func sector(
	origin: Vector3, direction: Vector3, inner: float, outer: float, half_angle: float
) -> PackedVector2Array:
	var centre := flat(origin)
	var aim := Vector2(direction.x, direction.z)
	aim = aim.normalized() if not aim.is_zero_approx() else Vector2(0.0, -1.0)
	var near := clampf(inner, 0.0, maxf(0.0, outer) * 0.99)
	var far := maxf(0.0, outer)

	var polygon := PackedVector2Array()
	for i in ARC_POINTS + 1:
		var angle := lerpf(-half_angle, half_angle, float(i) / ARC_POINTS)
		polygon.append(centre + aim.rotated(angle) * far)
	if near <= 0.001:
		polygon.append(centre)
		return polygon
	for i in ARC_POINTS + 1:
		var angle := lerpf(half_angle, -half_angle, float(i) / ARC_POINTS)
		polygon.append(centre + aim.rotated(angle) * near)
	return polygon


## The car's collision box as it sits right now, grown by `padding` on every side.
static func hurtbox(car: ArcadeVehicle, padding: float = 0.0) -> PackedVector2Array:
	var size := DEFAULT_BODY
	var frame := car.global_transform
	for child in car.get_children():
		var shape := child as CollisionShape3D
		if shape != null and shape.shape is BoxShape3D:
			var box := (shape.shape as BoxShape3D).size
			size = Vector2(box.x, box.z)
			frame = shape.global_transform
			break
	var half := size * 0.5 + Vector2.ONE * maxf(0.0, padding)
	var polygon := PackedVector2Array()
	for corner in [
		Vector3(-half.x, 0.0, -half.y),
		Vector3(half.x, 0.0, -half.y),
		Vector3(half.x, 0.0, half.y),
		Vector3(-half.x, 0.0, half.y),
	]:
		polygon.append(flat(frame * corner))
	return polygon


## Area-weighted centre of where `a` and `b` overlap, or Vector2.INF when they do
## not touch. That centre is the contact point the hit and the draw act from.
static func contact(a: PackedVector2Array, b: PackedVector2Array) -> Vector2:
	var pieces := Geometry2D.intersect_polygons(a, b)
	var total := 0.0
	var weighted := Vector2.ZERO
	for piece in pieces:
		var area := absf(_signed_area(piece))
		if area <= 0.000001:
			continue
		total += area
		weighted += _centroid(piece) * area
	if total <= 0.000001:
		return Vector2.INF
	return weighted / total


## Both measured from the polygon's first vertex rather than the world origin.
## Vector2 is single precision, and the shoelace terms are products of absolute
## coordinates: 7000 m out -- where the test harness swings -- they cancel badly
## enough to drag a centroid a quarter of a metre sideways. Relative to the shape
## itself the terms stay small and the answer stays put wherever the arena is.
static func _signed_area(polygon: PackedVector2Array) -> float:
	if polygon.is_empty():
		return 0.0
	var anchor := polygon[0]
	var sum := 0.0
	for i in polygon.size():
		var p := polygon[i] - anchor
		var q := polygon[(i + 1) % polygon.size()] - anchor
		sum += p.x * q.y - q.x * p.y
	return sum * 0.5


static func _centroid(polygon: PackedVector2Array) -> Vector2:
	if polygon.is_empty():
		return Vector2.INF
	var anchor := polygon[0]
	var area := _signed_area(polygon)
	if absf(area) <= 0.000001:
		var mean := Vector2.ZERO
		for p in polygon:
			mean += p - anchor
		return anchor + mean / float(polygon.size())
	var c := Vector2.ZERO
	for i in polygon.size():
		var p := polygon[i] - anchor
		var q := polygon[(i + 1) % polygon.size()] - anchor
		var cross := p.x * q.y - q.x * p.y
		c += (p + q) * cross
	return anchor + c / (6.0 * area)
