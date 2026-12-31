// Would letting light bounce more than once make the bounce lights more accurate?
//   second_bounce [paths] [threads] [fresh]
// Lights two streets, two halls and some rooms the way src/BounceTracing.luau does, then
// again with more bounces, and compares each with a path tracer that follows
// light until almost nothing is left. Prints the same text every run.
//
// The ways compared:
//   one bounce     what BounceLight does now
//   traced N       every surface a probe sees sends N rays to find what lights it.
//                  Those surfaces need sun rays of their own at every update
//   traced N, sky  the same, and rays that escape decide how much sky a surface
//                  sees, instead of assuming nothing is in the way
//   reused N       every surface borrows the light worked out at the probes around
//                  it, N times over. No rays at all
//   sky N          one bounce, but N rays during setup find how much sky each surface
//                  sees. No extra rays at an update
//   sky N, reused N   both of those
//
// The test, fixed before the first run. Brightness overall can be retuned, so each
// way first gets the one scale that suits it best over everything. It is worth
// building if, against one bounce:
//   - the average error falls by at least 25%,
//   - in the halls it falls by at least 30%,
//   - no group of scenes gets worse by more than 2 points, and
//   - it needs at most 2.5 times the sun rays at each update.
//
// Two things changed after the first run. The error was the average of each light's
// own percentage, which a few almost black lights decided; by that measure nothing
// passed. It is now the total difference as a share of the total light. And the
// "sky" ways without a second bounce were added, because the first run showed the
// sky mattered most. "fresh" runs everything on scenes and suns that were not used
// to choose them. Rooms side by side were added at the same time, to look for light
// leaking through walls.
//
// Result with 256 paths: tracing a second bounce fails. On its own it makes things
// worse, because the sky already lights hidden surfaces too much. "sky 4, reused 4"
// passes on both sets of scenes with no extra rays at an update: the error falls
// from 59% to 13% on the first set and from 66% to 12% on the fresh one.
#include "bounce_light.h"

#include <atomic>
#include <functional>
#include <string>
#include <thread>

constexpr int MOST_BOUNCES = 64;
constexpr double ENOUGH = 0.0005; // a path stops when it carries less than this

struct Place {
    Scene scene;
    std::string group;
    std::vector<Probe> probes;
    double low = -HALF, high = HALF; // the area the probes cover, both ways
};

// Its own numbers for every probe, so threads can't change the answer
struct Random {
    uint32_t state;
    double unit() {
        state ^= state << 13, state ^= state >> 17, state ^= state << 5;
        return state / 4294967296.0;
    }
};

// A direction from a surface, more often near its normal (cosine weighted)
static Vec around(Vec n, double u, double v) {
    const double z = std::sqrt(1 - u), ring = std::sqrt(u), angle = v * 2 * PI;
    const Vec side = unitOf(std::fabs(n.y) < 0.9 ? Vec{n.z, 0, -n.x} : Vec{0, -n.z, n.y});
    const Vec up{n.y * side.z - n.z * side.y, n.z * side.x - n.x * side.z, n.x * side.y - n.y * side.x};
    const double p = std::cos(angle) * ring, q = std::sin(angle) * ring;
    return unitOf({side.x * p + up.x * q + n.x * z, side.y * p + up.y * q + n.y * z, side.z * p + up.z * q + n.z * z});
}

static bool follow(Scene& scene, vec3 from, Vec d, Sample& found) {
    const Hit hit = shoot(scene, from, narrow(d), MAX_DISTANCE, false);
    if (hit.triangle < 0) return false;
    const vec3 facing = normal({scene.triangles.data()}, hit.triangle);
    Vec n{facing.x, facing.y, facing.z};
    if (dot3(n, d) > 0) n = {-n.x, -n.y, -n.z};
    const Surface& surface = scene.surfaces[scene.surfaceOf[scene.order[hit.triangle]]];
    const vec3 colour = narrow({surface.colour.r, surface.colour.g, surface.colour.b});
    found = {narrow({from.x + d.x * hit.distance + n.x * SURFACE_GAP, from.y + d.y * hit.distance + n.y * SURFACE_GAP, from.z + d.z * hit.distance + n.z * SURFACE_GAP}),
             narrow(n), colour, colour * (surface.glows ? 1.0f : 0.0f)};
    return true;
}

// Direct sun on a surface, and how many rays that took
static double sunOn(Scene& scene, const Sample& s, const Sky& sky, long long* rays) {
    const double facing = s.normal.x * sky.toLight.x + s.normal.y * sky.toLight.y + s.normal.z * sky.toLight.z;
    if (facing <= 0 || sky.strength <= 0) return 0;
    if (rays) ++*rays;
    return shoot(scene, s.at, narrow(sky.toLight), MAX_DISTANCE, true).triangle < 0 ? facing * sky.strength : 0;
}

// Light leaving a surface, given what arrives from other surfaces and its share of the sky
static Colour leaving(const Sample& s, const Sky& sky, double sun, double open, Colour arriving) {
    const double fill = sky.fillStrength * open;
    return {s.colour.x * (sky.light.r * sun + sky.fill.r * fill + arriving.r) + s.glow.x * sky.glow,
            s.colour.y * (sky.light.g * sun + sky.fill.g * fill + arriving.g) + s.glow.y * sky.glow,
            s.colour.z * (sky.light.b * sun + sky.fill.b * fill + arriving.b) + s.glow.z * sky.glow};
}
static double openOf(const Sample& s) { return 0.5 + 0.5 * s.normal.y; }

static void add(Colour& to, Colour c, double share) { to.r += c.r * share, to.g += c.g * share, to.b += c.b * share; }

// ---- The reference: light arriving at a surface by every route

static Colour arrivingAt(Scene& scene, Sample s, const Sky& sky, int paths, int mostBounces, Random& random) {
    Colour total{0, 0, 0};
    const double turn = random.unit();
    for (int path = 0; path < paths; path++) {
        Sample here = s;
        double r = 1, g = 1, b = 1;
        for (int bounce = 0; bounce < mostBounces; bounce++) {
            // The first direction is spread evenly over the paths, which settles sooner
            const double u = bounce == 0 ? (path + random.unit()) / paths : random.unit();
            const double v = bounce == 0 ? std::fmod(path * 0.6180339887498949 + turn, 1.0) : random.unit();
            Sample next;
            if (!follow(scene, here.at, around({here.normal.x, here.normal.y, here.normal.z}, u, v), next)) {
                total.r += r * sky.fill.r * sky.fillStrength, total.g += g * sky.fill.g * sky.fillStrength, total.b += b * sky.fill.b * sky.fillStrength;
                break;
            }
            const Colour direct = leaving(next, sky, sunOn(scene, next, sky, nullptr), 0, {0, 0, 0});
            total.r += r * direct.r, total.g += g * direct.g, total.b += b * direct.b;
            r *= next.colour.x, g *= next.colour.y, b *= next.colour.z;
            if (std::max({r, g, b}) < ENOUGH) break;
            here = next;
        }
    }
    return {total.r / paths, total.g / paths, total.b / paths};
}

// The sky has a uniform brightness, so rays that escape give a surface facing up
// all of it and a wall half: the same as BounceLight's formula, minus what is hidden
static Colour reference(Scene& scene, const Probe& probe, const Sky& sky, int paths, uint32_t seed) {
    Colour sum{0, 0, 0};
    Random random{seed * 2654435761u + 1};
    for (const Sample& s : probe.samples)
        add(sum, leaving(s, sky, sunOn(scene, s, sky, nullptr), 0, arrivingAt(scene, s, sky, paths, MOST_BOUNCES, random)), 1.0 / RAYS_PER_PROBE);
    return sum;
}

// ---- The ways to do it in a game

static Colour oneBounce(Scene& scene, const Probe& probe, const Sky& sky, long long* rays) {
    Colour sum{0, 0, 0};
    for (const Sample& s : probe.samples) add(sum, leaving(s, sky, sunOn(scene, s, sky, rays), openOf(s), {0, 0, 0}), 1.0 / RAYS_PER_PROBE);
    return sum;
}

static Colour traced(Scene& scene, const Probe& probe, const Sky& sky, int count, bool checkSky, bool bounce, long long* rays, long long* setup) {
    Colour sum{0, 0, 0};
    for (size_t i = 0; i < probe.samples.size(); i++) {
        const Sample& s = probe.samples[i];
        Colour arriving{0, 0, 0};
        int escaped = 0;
        for (int k = 0; k < count; k++) {
            // Fixed directions, different for neighbouring surfaces
            const double index = double(i) * count + k + 0.5;
            const double u = (k + std::fmod(index * 0.7548776662466927, 1.0)) / count, v = std::fmod(index * 0.5698402909980532, 1.0);
            Sample next;
            if (setup) ++*setup;
            if (!follow(scene, s.at, around({s.normal.x, s.normal.y, s.normal.z}, u, v), next))
                escaped++;
            else if (bounce)
                add(arriving, leaving(next, sky, sunOn(scene, next, sky, rays), openOf(next), {0, 0, 0}), 1.0 / count);
        }
        add(sum, leaving(s, sky, sunOn(scene, s, sky, rays), checkSky ? double(escaped) / count : openOf(s), arriving), 1.0 / RAYS_PER_PROBE);
    }
    return sum;
}

// Light at a point, mixed from the four probes around it. Probes inside things are missing.
static Colour between(const Place& place, const std::vector<Colour>& values, vec3 at) {
    Colour sum{0, 0, 0};
    double total = 0;
    for (size_t i = 0; i < place.probes.size(); i++) {
        const double x = 1 - std::fabs(place.probes[i].at.x - at.x) / SPACING, z = 1 - std::fabs(place.probes[i].at.z - at.z) / SPACING;
        if (x > 0 && z > 0) add(sum, values[i], x * z), total += x * z;
    }
    if (total > 0) return {sum.r / total, sum.g / total, sum.b / total};
    return {0, 0, 0};
}

static std::vector<Colour> reused(Place& place, const std::vector<Colour>& first, int times) {
    std::vector<Colour> values = first;
    for (int t = 0; t < times; t++) {
        std::vector<Colour> next = first;
        for (size_t i = 0; i < place.probes.size(); i++)
            for (const Sample& s : place.probes[i].samples) {
                const Colour arriving = between(place, values, s.at);
                add(next[i], {s.colour.x * arriving.r, s.colour.y * arriving.g, s.colour.z * arriving.b}, 1.0 / RAYS_PER_PROBE);
            }
        values = next;
    }
    return values;
}

// ---- Places

// A hall with a doorway and windows on one side, pillars, one red wall and a neon sign
static Scene makeHall(bool bright, bool fresh) {
    Scene scene;
    const Colour paint = bright ? Colour{235, 232, 225} : Colour{150, 145, 140};
    addBox(scene, {0, -0.5, 0}, {400, 1, 400}, 0, {140, 138, 132});
    addBox(scene, {0, 0.1, 0}, {144, 0.2, 144}, 0, bright ? Colour{180, 160, 130} : Colour{110, 90, 75});
    addBox(scene, {0, 31, 0}, {146, 2, 146}, 0, paint);
    addBox(scene, {-73, 15, 0}, {2, 30, 144}, 0, fresh ? Colour{60, 110, 190} : Colour{200, 60, 50});
    addBox(scene, {0, 15, -73}, {144, 30, 2}, 0, paint);
    addBox(scene, {0, 15, 73}, {144, 30, 2}, 0, paint);
    // The open side: wall below and above a long window, with posts and a doorway
    for (int k = -3; k <= 3; k++) addBox(scene, {73, 15, k * 24.0}, {2, 30, 4}, 0, paint);
    // The fresh hall has a lower window
    addBox(scene, {73, fresh ? 23.0 : 26.0, 0}, {2, fresh ? 14.0 : 8.0, 144}, 0, paint);
    addBox(scene, {73, 3, -42}, {2, 6, 60}, 0, paint);
    addBox(scene, {73, 3, 42}, {2, 6, 60}, 0, paint);
    for (int i = -1; i <= 1; i += 2)
        for (int k = -1; k <= 1; k++) addBox(scene, {i * (fresh ? 34.0 : 24.0), 15, k * (fresh ? 40.0 : 48.0)}, {4, 30, 4}, 0.3, paint);
    if (fresh) addBox(scene, {30, 12, -71.7}, {16, 5, 0.6}, 0, {255, 170, 50}, true);
    else addBox(scene, {-20, 14, 71.7}, {24, 6, 0.6}, 0, {60, 220, 255}, true);
    addBox(scene, {20, 3, -30}, {10, 6, 10}, 0.5, {90, 120, 170});
    finish(scene);
    return scene;
}

// Four rooms side by side, where borrowed light could leak through the walls: one
// with a window, one with a neon sign, one with only a doorway, and one shut
static Scene makeRooms(bool fresh) {
    Scene scene;
    const Colour paint = fresh ? Colour{200, 190, 175} : Colour{225, 222, 215}, trim{120, 130, 140};
    const double thick = fresh ? 1 : 2;
    addBox(scene, {0, -0.5, 0}, {400, 1, 400}, 0, {140, 138, 132});
    addBox(scene, {0, 25, 0}, {146, 2, 146}, 0, paint);
    addBox(scene, {-73, 12, 0}, {2, 24, 144}, 0, paint);
    addBox(scene, {0, 12, -73}, {144, 24, 2}, 0, paint);
    addBox(scene, {0, 12, 73}, {144, 24, 2}, 0, paint);
    // The window is in the wall at +x, on the +z side
    addBox(scene, {73, 12, -36}, {2, 24, 72}, 0, paint);
    addBox(scene, {73, 2, 36}, {2, 4, 72}, 0, paint);
    addBox(scene, {73, 22, 36}, {2, 4, 72}, 0, paint);
    // Dividing walls; a doorway joins the window room and the room behind it
    addBox(scene, {0, 12, -36}, {thick, 24, 72}, 0, trim);
    addBox(scene, {0, 12, 13}, {thick, 24, 26}, 0, trim);
    addBox(scene, {0, 12, 59}, {thick, 24, 26}, 0, trim);
    addBox(scene, {0, 20, 36}, {thick, 8, 20}, 0, trim);
    addBox(scene, {36, 12, 0}, {72, 24, thick}, 0, paint);
    addBox(scene, {-36, 12, 0}, {72, 24, thick}, 0, paint);
    addBox(scene, {36, 14, -71.7}, {24, 6, 0.6}, 0, fresh ? Colour{120, 255, 120} : Colour{255, 70, 170}, true);
    finish(scene);
    return scene;
}

static void placeProbes(Place& place) {
    const int count = int((place.high - place.low) / SPACING);
    for (int i = 0; i < count; i++)
        for (int k = 0; k < count; k++) {
            const double x = place.low + (i + 0.5) * SPACING, z = place.low + (k + 0.5) * SPACING;
            double ground = 0;
            if (!groundBelow(place.scene, x, z, ground)) continue;
            Probe probe{{x, ground + HEIGHT, z}, false, {}};
            if (look(place.scene, probe)) place.probes.push_back(probe);
        }
}

// ---- Checks with exact answers

static bool check(const char* name, double got, double want, double limit) {
    const bool good = std::fabs(got - want) <= limit * want;
    std::printf("%s  %s: %.5f, expected %.5f (within %.1f%%)\n", good ? "PASS" : "FAIL", name, got, want, limit * 100);
    return good;
}

static bool checkKnownAnswers() {
    // Inside a closed box whose every side glows and reflects the share p, light
    // builds up to p / (1 - p) wherever you look
    bool pass = true;
    const Sky dark{{0, 1, 0}, {0, 0, 0}, 0, {0, 0, 0}, 0, 1};
    for (double paint : {120.0, 200.0, 235.0}) {
        Scene scene;
        addBox(scene, {0, 0, 0}, {40, 30, 50}, 0, {paint, paint, paint}, true);
        finish(scene);
        const double p = std::pow(paint / 255, 2.2);
        Probe probe{{3, -2, 5}, false, {}};
        look(scene, probe); // says it is stuck inside, which is the idea
        for (Sample& s : probe.samples) { // look() turned the normals inwards already
            s.colour = narrow({p, p, p}), s.glow = s.colour;
        }
        const Colour got = reference(scene, probe, dark, 256, 7);
        char name[80];
        std::snprintf(name, sizeof name, "closed glowing box, reflecting %.0f%%", p * 100);
        pass &= check(name, got.g, p / (1 - p), 0.01);
    }
    // Open sky and nothing else: a
    // floor must receive exactly the brightness of the sky
    Scene flat;
    addBox(flat, {0, -0.5, 0}, {4000, 1, 4000}, 0, {180, 180, 180});
    finish(flat);
    const Sky sky{{0, 1, 0}, {1, 1, 1}, 0.4, {0.3, 0.3, 0.3}, 0.5, 0};
    Random random{99};
    const Sample floor{{0, float(SURFACE_GAP), 0}, {0, 1, 0}, {1, 1, 1}, {0, 0, 0}};
    pass &= check("sky on open ground", arrivingAt(flat, floor, sky, 64, MOST_BOUNCES, random).g, 0.15, 1e-9);
    // The foot of an endless wall sees half the sky, and the wall's reflection of
    // the sun is left out by putting the sun behind it
    Scene corner;
    addBox(corner, {0, -0.5, 0}, {4000, 1, 4000}, 0, {0, 0, 0});
    addBox(corner, {-10, 1000, 0}, {20, 2000, 4000}, 0, {0, 0, 0});
    finish(corner);
    const Sample foot{{float(SURFACE_GAP), float(SURFACE_GAP), 0}, {0, 1, 0}, {1, 1, 1}, {0, 0, 0}};
    pass &= check("sky at the foot of a wall", arrivingAt(corner, foot, sky, 20000, MOST_BOUNCES, random).g, 0.075, 0.01);
    return pass;
}

// ---- Results

struct Way {
    std::string name;
    std::vector<Colour> values; // one per case
    long long rays = 0, setup = 0;
    double scale = 1;
};
struct Case {
    int place, probe, sky;
    std::string group;
};

static double most(Colour c) { return std::max({c.r, c.g, c.b}); }

int main(int argc, char** argv) {
    const int paths = argc > 1 ? std::atoi(argv[1]) : 64, workers = argc > 2 ? std::atoi(argv[2]) : 8;
    const bool fresh = argc > 3 && std::string(argv[3]) == "fresh";
    if (paths < 1 || workers < 1) return std::fprintf(stderr, "usage: second_bounce [paths] [threads] [fresh]\n"), 2;
    if (!checkKnownAnswers()) return 1;

    std::vector<Place> places(5);
    places[0].scene = makeStreet(fresh ? 2001 : 1001), places[1].scene = makeStreet(fresh ? 2002 : 1002);
    places[2].scene = makeHall(true, fresh), places[3].scene = makeHall(false, fresh);
    places[4].scene = makeRooms(fresh);
    for (int i = 0; i < 5; i++) {
        places[i].group = i < 2 ? "street" : i < 4 ? "hall" : "rooms";
        if (i >= 2) places[i].low = -72, places[i].high = 72;
        placeProbes(places[i]);
        std::printf("%s %d: %zu triangles, %zu probes\n", places[i].group.c_str(), i % 2 + 1, places[i].scene.triangles.size(), places[i].probes.size());
    }
    std::printf("%s scenes\n", fresh ? "fresh" : "first");
    // Morning sun into the hall's open side, high sun, and night with only neon and sky
    std::vector<Sky> skies = {skyFor(unitOf({0.8, 0.45, 0.25})), skyFor(unitOf({0.35, 0.9, -0.2})), skyFor(unitOf({0, -1, 0.1}))};
    if (fresh) skies[0] = skyFor(unitOf({0.7, 0.3, -0.5})), skies[1] = skyFor(unitOf({-0.4, 0.8, 0.45}));

    std::vector<Case> cases;
    for (int p = 0; p < 5; p++)
        for (int s = 0; s < 3; s++)
            for (int i = 0; i < int(places[p].probes.size()); i++) cases.push_back({p, i, s, places[p].group + (s < 2 ? ", day" : ", night")});

    std::vector<Way> ways = {{"one bounce", {}}, {"traced 1", {}}, {"traced 1, sky", {}}, {"traced 4", {}}, {"traced 4, sky", {}}, {"reused 1", {}}, {"reused 4", {}}, {"sky 1", {}}, {"sky 4", {}}, {"sky 4, reused 1", {}}, {"sky 4, reused 4", {}}, {"sky 1, reused 4", {}}};
    const size_t count = cases.size();
    for (Way& w : ways) w.values.resize(count);
    std::vector<Colour> truth(count), again(count);
    std::vector<std::vector<long long>> rays(ways.size(), std::vector<long long>(count)), setup = rays;
    std::atomic<size_t> next{0};
    std::vector<std::thread> threads;
    for (int w = 0; w < workers; w++)
        threads.emplace_back([&] {
            for (size_t c; (c = next++) < count;) {
                Place& place = places[cases[c].place];
                const Probe& probe = place.probes[cases[c].probe];
                const Sky& sky = skies[cases[c].sky];
                truth[c] = reference(place.scene, probe, sky, paths, uint32_t(c + 1));
                again[c] = reference(place.scene, probe, sky, paths, uint32_t(c + 100001));
                ways[0].values[c] = oneBounce(place.scene, probe, sky, &rays[0][c]);
                ways[1].values[c] = traced(place.scene, probe, sky, 1, false, true, &rays[1][c], &setup[1][c]);
                ways[2].values[c] = traced(place.scene, probe, sky, 1, true, true, &rays[2][c], &setup[2][c]);
                ways[3].values[c] = traced(place.scene, probe, sky, 4, false, true, &rays[3][c], &setup[3][c]);
                ways[4].values[c] = traced(place.scene, probe, sky, 4, true, true, &rays[4][c], &setup[4][c]);
                ways[7].values[c] = traced(place.scene, probe, sky, 1, true, false, &rays[7][c], &setup[7][c]);
                ways[8].values[c] = traced(place.scene, probe, sky, 4, true, false, &rays[8][c], &setup[8][c]);
            }
        });
    for (std::thread& t : threads) t.join();
    // Reused light needs every probe of a place, so it comes after
    for (size_t c = 0; c < count;) {
        Place& place = places[cases[c].place];
        const size_t size = place.probes.size();
        const int from[] = {0, 0, 8, 8, 7}, to[] = {5, 6, 9, 10, 11}, times[] = {1, 4, 1, 4, 4};
        for (int k = 0; k < 5; k++) {
            const auto start = ways[from[k]].values.begin() + c;
            const std::vector<Colour> values = reused(place, {start, start + size}, times[k]);
            std::copy(values.begin(), values.end(), ways[to[k]].values.begin() + c);
        }
        c += size;
    }
    for (size_t w = 0; w < ways.size(); w++)
        for (size_t c = 0; c < count; c++) ways[w].rays += rays[w][c], ways[w].setup += setup[w][c];
    ways[5].rays = ways[6].rays = ways[0].rays;
    for (int k : {9, 10}) ways[k].rays = ways[8].rays, ways[k].setup = ways[8].setup;
    ways[11].rays = ways[7].rays, ways[11].setup = ways[7].setup;

    double noise = 0, light = 0;
    for (size_t c = 0; c < count; c++) noise += std::fabs(most(truth[c]) - most(again[c])), light += most(again[c]);
    std::printf("%zu lights compared. Two runs of the reference differ by %.2f%% of the light\n\n", count, noise / light * 100);

    const std::vector<std::string> groups = {"street, day", "street, night", "hall, day", "hall, night", "rooms, day", "rooms, night"};
    auto error = [&](const Way& w, double scale, const std::function<bool(const Case&)>& keep) {
        double wrong = 0, light = 0;
        for (size_t c = 0; c < count; c++)
            if (keep(cases[c])) wrong += std::fabs(most(w.values[c]) * scale - most(truth[c])), light += most(truth[c]);
        return wrong / light * 100;
    };
    // Groups have different numbers of lights, so each group counts the same
    auto overall = [&](const Way& w, double scale) {
        double sum = 0;
        for (const std::string& g : groups) sum += error(w, scale, [&](const Case& c) { return c.group == g; }) / double(groups.size());
        return sum;
    };
    auto halls = [&](const Way& w) {
        return (error(w, w.scale, [](const Case& c) { return c.group == "hall, day"; }) + error(w, w.scale, [](const Case& c) { return c.group == "hall, night"; })) / 2;
    };
    for (Way& w : ways) {
        double best = 1e9;
        for (double scale = 0.2; scale < 5; scale *= 1.005)
            if (overall(w, scale) < best) best = overall(w, scale), w.scale = scale;
    }

    std::printf("Brightness against the reference before any rescaling (0%% is exact)\n  %-17s", "");
    for (const std::string& g : groups) std::printf("%14s", g.c_str());
    std::printf("\n");
    for (const Way& w : ways) {
        std::printf("  %-17s", w.name.c_str());
        for (const std::string& g : groups) {
            double got = 0, want = 0;
            for (size_t c = 0; c < count; c++)
                if (cases[c].group == g) got += most(w.values[c]), want += most(truth[c]);
            std::printf("%+13.1f%%", (got / want - 1) * 100);
        }
        std::printf("\n");
    }
    std::printf("\nError as a share of the light, after giving each way its best single scale\n  %-17s", "");
    for (const std::string& g : groups) std::printf("%14s", g.c_str());
    std::printf("%10s%8s%10s%12s%12s\n", "overall", "scale", "colour", "sun rays", "setup rays");
    for (const Way& w : ways) {
        std::printf("  %-17s", w.name.c_str());
        for (const std::string& g : groups) std::printf("%13.1f%%", error(w, w.scale, [&](const Case& c) { return c.group == g; }));
        // Counted by brightness, as the colour of an almost black light doesn't show
        double colour = 0, total = 0;
        for (size_t c = 0; c < count; c++) {
            const Colour a = w.values[c], b = truth[c];
            if (most(a) <= 0 || most(b) <= 0) continue;
            colour += (std::fabs(a.r / most(a) - b.r / most(b)) + std::fabs(a.g / most(a) - b.g / most(b)) + std::fabs(a.b / most(a) - b.b / most(b))) / 3 * most(b), total += most(b);
        }
        colour /= total;
        std::printf("%9.1f%%%8.2f%9.1f%%%11.2fx%12.0f\n", overall(w, w.scale), w.scale, colour * 100, double(w.rays) / double(ways[0].rays), RAYS_PER_PROBE + double(w.setup) / double(count));
    }

    std::printf("\nThe test\n");
    const Way& now = ways[0];
    bool any = false;
    for (size_t k = 1; k < ways.size(); k++) {
        const Way& w = ways[k];
        const double all = (1 - overall(w, w.scale) / overall(now, now.scale)) * 100, inside = (1 - halls(w) / halls(now)) * 100;
        double worse = -1e9;
        for (const std::string& g : groups) {
            const auto here = [&](const Case& c) { return c.group == g; };
            worse = std::fmax(worse, error(w, w.scale, here) - error(now, now.scale, here));
        }
        const double cost = double(w.rays) / double(now.rays);
        const bool good = all >= 25 && inside >= 30 && worse <= 2 && cost <= 2.5;
        std::printf("  %s  %-16s error cut %.1f%% (25 needed), halls %.1f%% (30), worst group %+.1f points (2 allowed), sun rays %.2fx (2.5 allowed)\n", good ? "PASS" : "FAIL", w.name.c_str(), all, inside, worse, cost);
        any = any || good;
    }
    return any ? 0 : 1;
}
