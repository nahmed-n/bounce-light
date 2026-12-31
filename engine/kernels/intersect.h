// Ray intersection kernels. A miss is infinity.
#pragma once
#include "dialect.h"

constexpr float TINY = 1e-9f;

HELPER float inverse(float d) { return 1.0f / (absf(d) < TINY ? TINY : d); }

// 1 / direction, safe for rays that run along an axis
KERNEL vec3 inverseDirection(vec3 d) { return {inverse(d.x), inverse(d.y), inverse(d.z)}; }

// Distance to a sphere. direction must have length 1.
// Measures how far the ray's closest point is from the centre. The textbook
// b*b - c loses too much precision for rays that only just graze the sphere.
KERNEL float hitSphere(vec3 origin, vec3 direction, vec3 centre, float radius) {
    vec3 toOrigin = origin - centre;
    float b = dot(toOrigin, direction);
    vec3 closest = toOrigin - direction * b;
    float discriminant = radius * radius - dot(closest, closest);
    if (discriminant < 0) return MISS;
    float distance = -b - squareRoot(discriminant);
    return distance > 0 ? distance : MISS;
}

// Distance at which a ray enters a box; 0 if it starts inside.
KERNEL float hitBox(vec3 origin, vec3 inverseDir, vec3 low, vec3 high) {
    vec3 a = (low - origin) * inverseDir;
    vec3 b = (high - origin) * inverseDir;
    vec3 enter = min3(a, b);
    vec3 leave = max3(a, b);
    float nearest = maxf(maxf(enter.x, enter.y), maxf(enter.z, 0));
    float farthest = minf(minf(leave.x, leave.y), leave.z);
    return nearest <= farthest ? nearest : MISS;
}

// Distance to a triangle given one corner and the two edges leaving it.
// Moller-Trumbore, both sides.
KERNEL float hitTriangle(vec3 origin, vec3 direction, vec3 corner, vec3 edge1, vec3 edge2) {
    vec3 p = cross(direction, edge2);
    float det = dot(edge1, p);
    if (absf(det) < TINY) return MISS;
    float inverseDet = 1.0f / det;
    vec3 s = origin - corner;
    float u = dot(s, p) * inverseDet;
    if (u < 0 || u > 1) return MISS;
    vec3 q = cross(s, edge1);
    float v = dot(direction, q) * inverseDet;
    if (v < 0 || u + v > 1) return MISS;
    float distance = dot(edge2, q) * inverseDet;
    return distance > 0 ? distance : MISS;
}
