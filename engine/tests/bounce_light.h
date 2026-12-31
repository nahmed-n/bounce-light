// The maths of src/BounceTracing.luau and src/init.luau in C++, and a made-up
// street to try it on. Shared by the studies of the bounce lights.
#pragma once
#include "../kernels/bvh.h"
#include "shared.h"

#include <algorithm>
#include <cstdio>

constexpr double PI = 3.14159265358979323846;

// Copied from BounceTracing.luau
constexpr int RAYS_PER_PROBE = 128;
constexpr float MAX_DISTANCE = 700;
constexpr double SURFACE_GAP = 0.05;
// Copied from init.luau, with its default options
constexpr double LIGHT_SCALE = 1.8, MAX_BRIGHTNESS = 0.8, MAX_RANGE = 60, REACH = 2.6, SPACING = 24, HEIGHT = 16;
// Lighting in the phone test place: Brightness 3, OutdoorAmbient 0.27
constexpr double POWER = 3 / 2.8, AMBIENT = 0.27;

constexpr double HALF = 120; // the ground is 240 studs each way

struct Vec {
    double x, y, z;
};
struct Colour {
    double r, g, b;
};
struct Surface {
    Colour colour;
    bool glows;
};
struct Sky {
    Vec toLight;
    Colour light;
    double strength;
    Colour fill;
    double fillStrength, glow;
};
struct Sample {
    vec3 at, normal, colour, glow;
};
struct Probe {
    Vec at;
    bool edge; // placed above a shadow's edge, not on the grid
    std::vector<Sample> samples;
};
struct Scene {
    std::vector<vec3> corners;
    std::vector<int> surfaceOf, order;
    std::vector<Surface> surfaces;
    std::vector<Node> nodes;
    std::vector<Triangle> triangles;
    double top = 0;
};
struct Light {
    double raw[3], brightness;
};

static double dot3(Vec a, Vec b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static Vec unitOf(Vec v) {
    const double length = std::sqrt(dot3(v, v));
    return {v.x / length, v.y / length, v.z / length};
}
static vec3 narrow(Vec v) { return {float(v.x), float(v.y), float(v.z)}; }
static double lerp(double a, double b, double t) { return a + (b - a) * t; }

// ---- The scene

static void addBox(Scene& scene, Vec centre, Vec size, double turn, Colour paint, bool glows = false) {
    const int faces[36] = {0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4, 2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5};
    const double c = std::cos(turn), s = std::sin(turn);
    for (int i = 0; i < 36; i++) {
        const double x = (faces[i] & 1 ? 0.5 : -0.5) * size.x, y = (faces[i] & 2 ? 0.5 : -0.5) * size.y, z = (faces[i] & 4 ? 0.5 : -0.5) * size.z;
        scene.corners.push_back(narrow({centre.x + x * c + z * s, centre.y + y, centre.z - x * s + z * c}));
        if (i % 3 == 0) scene.surfaceOf.push_back(int(scene.surfaces.size()));
    }
    auto linear = [](double value) { return std::pow(value / 255, 2.2); };
    scene.surfaces.push_back({{linear(paint.r), linear(paint.g), linear(paint.b)}, glows});
    scene.top = std::fmax(scene.top, centre.y + size.y / 2);
}

// Builds the tree, once every box is in
static void finish(Scene& scene) {
    const int count = int(scene.surfaceOf.size());
    std::vector<vec3> centres(count);
    std::vector<Job> jobs(128);
    std::vector<Pause> pause(1);
    scene.order.resize(count), scene.nodes.resize(size_t(count) * 2), scene.triangles.resize(count);
    prepare({scene.corners.data()}, {centres.data()}, {scene.order.data()}, 0, count);
    Progress progress = begin({jobs.data()}, {pause.data()}, count);
    while (progress.waiting > 0)
        progress = buildSome({scene.corners.data()}, {centres.data()}, {scene.order.data()}, {scene.nodes.data()}, {jobs.data()}, {pause.data()}, progress.waiting, progress.nodeCount, 4000);
    pack({scene.corners.data()}, {scene.order.data()}, {scene.triangles.data()}, 0, count);
}

// A road with pavements, two rows of buildings each side, awnings, lamp posts,
// crates and a few neon signs. The seed changes sizes, gaps and colours.
static Scene makeStreet(uint32_t seed) {
    Scene scene;
    state = seed;
    const Colour paints[] = {{163, 162, 165}, {196, 112, 80}, {218, 200, 170}, {120, 130, 140}, {235, 232, 225}, {150, 70, 60}, {105, 125, 95}};
    addBox(scene, {0, -0.5, 0}, {HALF * 2, 1, HALF * 2}, 0, {140, 138, 132});
    addBox(scene, {0, 0.05, 0}, {24, 0.1, HALF * 2}, 0, {75, 75, 80});
    for (int side = -1; side <= 1; side += 2) {
        addBox(scene, {side * 17.0, 0.2, 0}, {10, 0.4, HALF * 2}, 0, {180, 178, 172});
        for (int row = 0; row < 2; row++) {
            double z = -HALF + range(0, 8);
            while (z < HALF - 14) {
                const double length = std::fmin(range(18, 38), HALF - z), deep = range(20, 28), tall = range(14, 68);
                const double x = side * (row == 0 ? 22 + deep / 2 : 74 + deep / 2);
                addBox(scene, {x, tall / 2 - 0.5, z + length / 2}, {deep, tall + 1, length}, 0, paints[int(unit() * 7)]);
                if (row == 0 && unit() < 0.5) addBox(scene, {side * 20.0, 10, z + length / 2}, {4, 0.5, length * 0.7}, 0, paints[int(unit() * 7)]);
                if (row == 0 && unit() < 0.25) addBox(scene, {side * 21.7, 13, z + length / 2}, {0.5, 3, 8}, 0, {255, 60, 140}, true);
                z += length + range(4, 14);
            }
        }
        for (double z = -100; z <= 100; z += 40) {
            addBox(scene, {side * 13.0, 9, z}, {0.6, 18, 0.6}, 0, {90, 90, 95});
            addBox(scene, {side * 11.0, 18, z}, {5, 0.5, 1}, 0, {90, 90, 95});
        }
        for (int i = 0; i < 10; i++) {
            const double size = range(2, 6);
            addBox(scene, {side * range(3, 20), size / 2, range(-110, 110)}, {size, size, size * 1.5}, range(0, 3), paints[int(unit() * 7)]);
        }
    }
    finish(scene);
    return scene;
}

static Hit shoot(Scene& scene, vec3 from, vec3 direction, float limit, bool anyHit) {
    return trace({scene.nodes.data()}, {scene.triangles.data()}, from, direction, limit, anyHit);
}

// ---- Copied from BounceTracing.luau and init.luau

static Vec sphereDirection(int index) {
    const double y = 1 - (index + 0.5) * 2 / RAYS_PER_PROBE, ring = std::sqrt(1 - y * y), angle = index * 2.399963229728653;
    return {std::cos(angle) * ring, y, std::sin(angle) * ring};
}

// False if the probe is stuck inside something
static bool look(Scene& scene, Probe& probe) {
    int insideHits = 0;
    const Vec at = probe.at;
    for (int ray = 0; ray < RAYS_PER_PROBE; ray++) {
        const Vec d = sphereDirection(ray);
        const Hit hit = shoot(scene, narrow(at), narrow(d), MAX_DISTANCE, false);
        if (hit.triangle < 0) continue;
        const vec3 facing = normal({scene.triangles.data()}, hit.triangle);
        Vec n{facing.x, facing.y, facing.z};
        if (dot3(n, d) > 0) {
            insideHits++;
            n = {-n.x, -n.y, -n.z};
        }
        const Surface& surface = scene.surfaces[scene.surfaceOf[scene.order[hit.triangle]]];
        const vec3 colour = narrow({surface.colour.r, surface.colour.g, surface.colour.b});
        probe.samples.push_back({narrow({at.x + d.x * hit.distance + n.x * SURFACE_GAP, at.y + d.y * hit.distance + n.y * SURFACE_GAP, at.z + d.z * hit.distance + n.z * SURFACE_GAP}),
                                 narrow(n), colour, colour * (surface.glows ? 1.0f : 0.0f)});
    }
    return insideHits <= RAYS_PER_PROBE / 3.0;
}

// clear[i] is the share of the sun that sample i can see
[[maybe_unused]] static Light gather(const Probe& probe, const Sky& sky, const double* clear) {
    double red = 0, green = 0, blue = 0;
    for (size_t i = 0; i < probe.samples.size(); i++) {
        const Sample& s = probe.samples[i];
        double facing = s.normal.x * sky.toLight.x + s.normal.y * sky.toLight.y + s.normal.z * sky.toLight.z;
        facing = facing > 0 && sky.strength > 0 ? facing * clear[i] : 0;
        const double open = 0.5 + 0.5 * s.normal.y, sun = sky.strength * facing, fill = sky.fillStrength * open;
        red += s.colour.x * (sky.light.r * sun + sky.fill.r * fill) + s.glow.x * sky.glow;
        green += s.colour.y * (sky.light.g * sun + sky.fill.g * fill) + s.glow.y * sky.glow;
        blue += s.colour.z * (sky.light.b * sun + sky.fill.b * fill) + s.glow.z * sky.glow;
    }
    Light light{{red / RAYS_PER_PROBE, green / RAYS_PER_PROBE, blue / RAYS_PER_PROBE}, 0};
    const double range = std::fmin(SPACING * REACH, MAX_RANGE);
    const double scale = LIGHT_SCALE / (1 + 0.79 * std::fmax(range / SPACING - 1.05, 0));
    light.brightness = std::fmin(std::max({light.raw[0], light.raw[1], light.raw[2]}) * scale, MAX_BRIGHTNESS);
    return light;
}

static Sky skyFor(Vec toSun) {
    const double sunUp = std::clamp(toSun.y / 0.2, 0.0, 1.0);
    const vec3 rounded = narrow(toSun); // Vector3 keeps 32 bits
    return {{rounded.x, rounded.y, rounded.z},
            {1, lerp(140, 240, sunUp) / 255, lerp(84, 214, sunUp) / 255},
            POWER * sunUp * 0.45,
            {AMBIENT, AMBIENT, AMBIENT},
            lerp(0.4, 0.15, sunUp),
            lerp(2.5, 0.3, sunUp)};
}

static bool groundBelow(Scene& scene, double x, double z, double& ground) {
    bool found = false;
    double y = scene.top + 1;
    for (int i = 0; i < 32; i++) {
        const Hit hit = shoot(scene, narrow({x, y, z}), {0, -1, 0}, float(scene.top + 3), false);
        if (hit.triangle < 0) break;
        y -= hit.distance;
        if (normal({scene.triangles.data()}, hit.triangle).y > 0.3f) ground = y, found = true;
        y -= 0.01;
    }
    return found;
}
