package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

Intersection :: struct {
	origin, dir, normal: rl.Vector3,
	uv:                  rl.Vector2,
	dist:                f32,
}

NO_INTERSECTION :: Intersection {
	dist = -1,
}

GameObject :: rl.Vector3

Surface :: struct {
	using _: GameObject,
	mat:     Material,
	dir:     rl.Vector3,
}

Sphere :: struct {
	using _:   GameObject,
	mat:       Material,
	radius:    f32,
	rotation:  rl.Vector3, // euler angles in degrees
}

GameObjectPtr :: union {
	^Sphere,
	^Surface,
}

ray_intersects_sphere :: proc(sphere: Sphere, origin, dir: rl.Vector3) -> Intersection {
	k := origin - sphere
	b := 2 * l.dot(dir, k)
	c := m.pow(l.length(k), 2) - m.pow(sphere.radius, 2)
	discriminant := m.pow(b, 2) - 4 * c
	result := NO_INTERSECTION
	if discriminant >= 0 {
		root := m.sqrt(discriminant)
		distance := (-b - root) / 2
		if distance >= 0 {
			normal := l.normalize((origin + dir * distance) - sphere)
			rotation := rl.Vector3{
				m.to_radians(sphere.rotation.x),
				m.to_radians(sphere.rotation.y),
				m.to_radians(sphere.rotation.z),
			}
			cos_x, sin_x := m.cos(rotation.x), m.sin(rotation.x)
			cos_y, sin_y := m.cos(rotation.y), m.sin(rotation.y)
			cos_z, sin_z := m.cos(rotation.z), m.sin(rotation.z)
			// apply the inverse z-y-x euler rotation to get local coordinates
			rotated_z := rl.Vector3{
				cos_z*normal.x + sin_z*normal.y,
				-sin_z*normal.x + cos_z*normal.y,
				normal.z,
			}
			rotated_y := rl.Vector3{
				cos_y*rotated_z.x - sin_y*rotated_z.z,
				rotated_z.y,
				sin_y*rotated_z.x + cos_y*rotated_z.z,
			}
			local_normal := rl.Vector3{
				rotated_y.x,
				cos_x*rotated_y.y + sin_x*rotated_y.z,
				-sin_x*rotated_y.y + cos_x*rotated_y.z,
			}
			uv := rl.Vector2{0.5 + local_normal.y * 0.5, 0.5 - local_normal.z * 0.5}
			result = Intersection{origin, dir, normal, uv, distance}
		}
	}

	return result
}

ray_intersects_surface :: proc(surface: Surface, origin, dir: rl.Vector3) -> Intersection {
	denominator := l.dot(surface.dir, dir)
	result := NO_INTERSECTION
	if denominator != 0 {
		distance := -l.dot(surface.dir, origin - surface) / denominator
		if distance > 0 {
			normal := l.normalize(surface.dir)
			reference_axis := rl.Vector3{0, 0, 1}
			if m.abs(normal.z) > 0.999 {
				reference_axis = rl.Vector3{0, 1, 0}
			}
			tangent := l.normalize(l.cross(reference_axis, normal))
			bitangent := l.cross(normal, tangent)
			point := origin + dir * distance
			relative_point := point - surface
			uv := rl.Vector2{l.dot(relative_point, tangent), l.dot(relative_point, bitangent)}
			result = Intersection{origin, dir, normal, uv, distance}
		}
	}

	return result
}

ray_intersects :: proc {
	ray_intersects_sphere,
	ray_intersects_surface,
}

material_of :: proc(object: GameObjectPtr) -> Material {
	material: Material = {
		phong_exp    = 100,
		reflectivity = 0,
		shader       = Plain_Color_Shader{rl.BLACK},
	}

	switch v in object {
	case ^Sphere:
		material = v.mat
	case ^Surface:
		material = v.mat
	}
	return material
}

cast_ray :: proc(origin, dir: rl.Vector3, limit: f32) -> (GameObjectPtr, Intersection) {
	nearest_ptr: GameObjectPtr = nil
	nearest := NO_INTERSECTION

	for &sp in spheres {
		i := ray_intersects(sp, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &sp
			nearest = i
		}
	}

	for &su in surfaces {
		i := ray_intersects(su, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &su
			nearest = i
		}
	}

	if limit != -1 && limit < nearest.dist {
		nearest_ptr = nil
		nearest = NO_INTERSECTION
	}

	return nearest_ptr, nearest
}

// TODO: cylinders and cones
// TODO: triangle/polygon support
// TODO: OBJ support
