// Would four shadow rays spread over the sun's disc change the bounce lights?
//   soft_sun [streets] [threads]
// Lights three made-up streets the way src/BounceTracing.luau and src/init.luau
// do, moves the sun in steps of 0.25 degrees (about what triggers an update) and
// measures how far each light jumps: with one ray, with four, and with 256 as
// the answer to aim for. Prints the same text every run; progress goes to stderr.
//
// The test, fixed before the first run. At 0.27 degrees (the real sun) or 1 degree
// (artistic: a roof 40 studs up gets a soft edge 1.4 studs wide):
//   - four rays cut the largest jump in Brightness by at least 30%, and
//   - the largest one-ray jump is at least 2% of that light's own brightness.
// "Largest" is over every street, path, probe and step. The other radii and the
// other ways of counting are printed for information and can't pass the test.
//
// Result: it passes with three streets, but only at 1 degree and only just. Four
// rays cut the largest jump by 40.8% there and by 16.8% at 0.27 degrees. Starting
// the sun an eighth of a degree earlier gives 25.3% at 1 degree, a fail.
#include "bounce_light.h"

#include <atomic>
#include <cstdlib>
#include <thread>

constexpr double STEP = 0.25; // degrees
constexpr int STEPS = 719;    // sunrise to sunset
constexpr double RADII[] = {0.27, 0.5, 1, 2};
constexpr bool SHIPPABLE[] = {true, false, true, false};
constexpr int RADIUS_COUNT = 4;
constexpr int REFERENCE = 256, FINER = 1024;
constexpr int REFERENCE_EVERY = 8; // 256 rays are slow, so only one probe in eight gets them

// ---- The disc

// Points on a disc of radius 1, always in the same places. The four sit on a
// square turned 18.4 degrees, so a shadow edge along either axis meets them one
// at a time. More than four follow a sunflower spiral, all with equal area.
static std::vector<std::pair<double, double>> discPoints(int count) {
    std::vector<std::pair<double, double>> points;
    for (int i = 0; i < count; i++) {
        const double ring = count == 4 ? std::sqrt(0.5) : std::sqrt((i + 0.5) / count);
        const double angle = count == 4 ? std::atan(1.0 / 3) + i * PI / 2 : i * 2.399963229728653;
        points.push_back({std::cos(angle) * ring, std::sin(angle) * ring});
    }
    return points;
}

// The sideways axes turn smoothly as the light moves, with no flip anywhere
// except a light straight below, which this study never has
static std::vector<Vec> discDirections(Vec l, double degrees, const std::vector<std::pair<double, double>>& points) {
    const double a = 1 / (1 + l.y), reach = std::tan(degrees * PI / 180);
    const Vec side{1 - l.x * l.x * a, -l.x, -l.x * l.z * a}, up{-l.x * l.z * a, -l.z, 1 - l.z * l.z * a};
    std::vector<Vec> out;
    for (auto [u, v] : points) {
        const double p = u * reach, q = v * reach;
        out.push_back(unitOf({l.x + side.x * p + up.x * q, l.y + side.y * p + up.y * q, l.z + side.z * p + up.z * q}));
    }
    return out;
}

static double clearShare(Scene& scene, const Sample& s, const std::vector<Vec>& directions) {
    int open = 0;
    for (const Vec& d : directions)
        open += s.normal.x * d.x + s.normal.y * d.y + s.normal.z * d.z > 0 && shoot(scene, s.at, narrow(d), MAX_DISTANCE, true).triangle < 0;
    return double(open) / double(directions.size());
}

// ---- Sun paths and probes

// Great circles, so every step is exactly 0.25 degrees
static Vec sunAt(int path, int step) {
    const double turn = (path == 0 ? 0 : 70) * PI / 180, tilt = (path == 0 ? 25 : 50) * PI / 180;
    const double t = (step + 1) * STEP * PI / 180;
    const double x = std::cos(t), z = std::sin(t) * std::sin(tilt);
    return unitOf({x * std::cos(turn) - z * std::sin(turn), std::sin(t) * std::cos(tilt), x * std::sin(turn) + z * std::cos(turn)});
}

static std::vector<Probe> makeProbes(Scene& scene) {
    std::vector<Probe> probes;
    auto add = [&](double x, double z, bool edge) {
        double ground = 0;
        if (!groundBelow(scene, x, z, ground)) return false;
        Probe probe{{x, ground + HEIGHT, z}, edge, {}};
        if (!look(scene, probe)) return false;
        probes.push_back(probe);
        return true;
    };
    const int count = int(HALF * 2 / SPACING);
    for (int i = 0; i < count; i++)
        for (int k = 0; k < count; k++) add(-HALF + (i + 0.5) * SPACING, -HALF + (k + 0.5) * SPACING, false);
    // Walk across the street and put a probe over the first edges of a shadow on the ground
    for (int path = 0; path < 2; path++)
        for (int step : {159, 279, 439, 559}) {
            const vec3 sun = narrow(sunAt(path, step));
            for (double z : {-57.0, 31.0}) {
                bool before = false;
                for (double x = -21; x <= 21; x += 0.25) {
                    double ground = 0;
                    if (!groundBelow(scene, x, z, ground)) continue;
                    const bool lit = shoot(scene, narrow({x, ground + SURFACE_GAP, z}), sun, MAX_DISTANCE, true).triangle < 0;
                    if (x > -21 && lit != before && add(x, z, true)) break;
                    before = lit;
                }
            }
        }
    return probes;
}

// ---- Results

// Light of one probe on one path, at every step, for one way of tracing
using Track = std::vector<Light>;
struct Run {
    int street, path;
    Vec at;
    bool edge, sampled; // sampled: also traced with 256 rays
    Track one, four[RADIUS_COUNT], reference[RADIUS_COUNT];
    double settled[RADIUS_COUNT] = {}, settledCount = 0; // worst change with 1,024 rays
    long long oneRays = 0, fourRays = 0;
};
struct Jump {
    double size = 0, share = 0; // share of that light's brightness, averaged over the two steps
    const Run* run = nullptr;
    int step = 0;
};

static double jumpAt(const Track& t, int step) { return std::fabs(t[step + 1].brightness - t[step].brightness); }
static double shareAt(const Track& t, int step) { return jumpAt(t, step) / ((t[step + 1].brightness + t[step].brightness) / 2); }
static double rawJumpAt(const Track& t, int step) {
    double most = 0;
    for (int k = 0; k < 3; k++) most = std::fmax(most, std::fabs(t[step + 1].raw[k] - t[step].raw[k]));
    return most;
}
static double percentile(std::vector<double> values, double share) {
    std::sort(values.begin(), values.end());
    return values[size_t(share * double(values.size() - 1))];
}

struct Summary {
    Jump largest;
    double raw = 0, share = 0, mean = 0, half = 0, p95 = 0, p99 = 0, noticeable = 0;
};
template <class Pick, class Keep> static Summary summarise(const std::vector<Run>& runs, Pick pick, Keep keep) {
    Summary s;
    std::vector<double> all;
    for (const Run& run : runs) {
        if (!keep(run)) continue;
        const Track& t = pick(run);
        for (int i = 0; i + 1 < STEPS; i++) {
            const double size = jumpAt(t, i), share = shareAt(t, i);
            if (size > s.largest.size) s.largest = {size, share, &run, i};
            s.raw = std::fmax(s.raw, rawJumpAt(t, i));
            s.share = std::fmax(s.share, share);
            s.mean += size, s.noticeable += share >= 0.02;
            all.push_back(size);
        }
    }
    s.mean /= double(all.size()), s.noticeable /= double(all.size());
    s.half = percentile(all, 0.5), s.p95 = percentile(all, 0.95), s.p99 = percentile(all, 0.99);
    return s;
}
static double cut(double before, double after) { return (1 - after / before) * 100; }

// ---- Checks with known answers

static bool check(const char* name, bool good, double got, double want) {
    std::printf("%s  %s: %.6f, expected %.6f\n", good ? "PASS" : "FAIL", name, got, want);
    return good;
}
static bool checkKnownAnswers() {
    // A point on the ground under the straight edge of a huge roof. As the edge
    // crosses the sun, the part still showing is a slice of a circle.
    Scene scene;
    addBox(scene, {-200, 40.5, 0}, {400, 1, 400}, 0, {255, 255, 255});
    finish(scene);
    double worst = 0, worstFour = 0;
    const double reach = std::tan(1 * PI / 180);
    const auto many = discDirections({0, 1, 0}, 1, discPoints(REFERENCE)), four = discDirections({0, 1, 0}, 1, discPoints(4));
    for (int i = -20; i <= 20; i++) {
        const double h = i / 20.0; // where the edge cuts the disc; the sun shows beyond it
        const Sample s{narrow({-h * reach * 40, 0, 0}), {0, 1, 0}, {1, 1, 1}, {0, 0, 0}};
        const double exact = (std::acos(h) - h * std::sqrt(1 - h * h)) / PI;
        worst = std::fmax(worst, std::fabs(clearShare(scene, s, many) - exact));
        worstFour = std::fmax(worstFour, std::fabs(clearShare(scene, s, four) - exact));
    }
    bool pass = check("half-hidden sun, worst error of 256 rays (limit 0.02)", worst < 0.02, worst, 0);
    pass &= check("half-hidden sun, worst error of 4 rays (limit 0.25)", worstFour < 0.25, worstFour, 0);
    // The axes must stay square, unit length and smooth along both paths
    double skew = 0, turn = 0;
    const std::vector<std::pair<double, double>> axes = {{1, 0}, {0, 1}};
    for (int path = 0; path < 2; path++)
        for (int step = 0; step + 1 < STEPS; step++) {
            const Vec l = sunAt(path, step), m = sunAt(path, step + 1);
            const auto a = discDirections(l, 1, axes), b = discDirections(m, 1, axes);
            for (int k = 0; k < 2; k++) {
                skew = std::fmax(skew, std::fabs(std::acos(std::fmin(1.0, dot3(a[k], l))) * 180 / PI - 1));
                turn = std::fmax(turn, std::acos(std::fmin(1.0, dot3(a[k], b[k]))) * 180 / PI);
            }
        }
    pass &= check("disc edge is 1 degree from the centre, worst error", skew < 1e-6, skew, 0);
    pass &= check("disc never flips, most a ray turns in a step (limit 0.27)", turn < 0.27, turn, STEP);
    return pass;
}

int main(int argc, char** argv) {
    const int streets = argc > 1 ? std::atoi(argv[1]) : 3, workers = argc > 2 ? std::atoi(argv[2]) : 6;
    if (streets < 1 || workers < 1) return std::fprintf(stderr, "usage: soft_sun [streets] [threads]\n"), 2;
    if (!checkKnownAnswers()) return 1;

    std::vector<Scene> scenes;
    std::vector<std::vector<Probe>> probes;
    std::vector<Run> runs;
    std::vector<const Probe*> probeOf;
    for (int s = 0; s < streets; s++) scenes.push_back(makeStreet(1001 + s));
    for (Scene& scene : scenes) probes.push_back(makeProbes(scene));
    for (int s = 0; s < streets; s++) {
        int edges = 0;
        for (const Probe& p : probes[s]) edges += p.edge;
        std::printf("street %d: %zu triangles, %zu grid probes, %d probes by shadow edges\n", s + 1, scenes[s].triangles.size(), probes[s].size() - edges, edges);
        for (int path = 0; path < 2; path++)
            for (const Probe& p : probes[s]) {
                Run run;
                run.street = s, run.path = path, run.at = p.at, run.edge = p.edge, run.sampled = runs.size() % REFERENCE_EVERY == 0;
                runs.push_back(run);
                probeOf.push_back(&p);
            }
    }

    const auto fourPoints = discPoints(4), manyPoints = discPoints(REFERENCE), finePoints = discPoints(FINER);
    std::atomic<size_t> next{0};
    std::vector<std::thread> threads;
    for (int w = 0; w < workers; w++)
        threads.emplace_back([&] {
            for (size_t r; (r = next++) < runs.size();) {
                Run& run = runs[r];
                const Probe& probe = *probeOf[r];
                Scene& scene = scenes[run.street];
                std::vector<double> clear(probe.samples.size());
                auto light = [&](const Sky& sky, const std::vector<Vec>& directions, long long* rays) {
                    for (size_t i = 0; i < clear.size(); i++) {
                        const Sample& s = probe.samples[i];
                        clear[i] = 0;
                        if (s.normal.x * sky.toLight.x + s.normal.y * sky.toLight.y + s.normal.z * sky.toLight.z <= 0) continue;
                        clear[i] = clearShare(scene, s, directions);
                        if (rays) *rays += (long long)directions.size();
                    }
                    return gather(probe, sky, clear.data());
                };
                for (int step = 0; step < STEPS; step++) {
                    const Sky sky = skyFor(sunAt(run.path, step));
                    run.one.push_back(light(sky, {sky.toLight}, &run.oneRays));
                    for (int k = 0; k < RADIUS_COUNT; k++) {
                        run.four[k].push_back(light(sky, discDirections(sky.toLight, RADII[k], fourPoints), k == 0 ? &run.fourRays : nullptr));
                        if (!run.sampled) continue;
                        run.reference[k].push_back(light(sky, discDirections(sky.toLight, RADII[k], manyPoints), nullptr));
                        if ((step + int(r) * 7) % 60 == 0) {
                            const Light finer = light(sky, discDirections(sky.toLight, RADII[k], finePoints), nullptr);
                            run.settled[k] = std::fmax(run.settled[k], std::fabs(finer.brightness - run.reference[k][step].brightness));
                            run.settledCount += k == 0;
                        }
                    }
                }
                if (r % 20 == 0) std::fprintf(stderr, "%zu of %zu\n", r, runs.size());
            }
        });
    for (std::thread& t : threads) t.join();

    long long oneRays = 0, fourRays = 0;
    double referenced = 0;
    double settledCount = 0, lowest = 1, highest = 0, average = 0;
    int clipped = 0;
    for (const Run& run : runs) {
        oneRays += run.oneRays, fourRays += run.fourRays, settledCount += run.settledCount, referenced += run.sampled ? STEPS : 0;
        for (const Light& l : run.one) {
            lowest = std::fmin(lowest, l.brightness), highest = std::fmax(highest, l.brightness), clipped += l.brightness >= MAX_BRIGHTNESS;
            average += l.brightness / double(runs.size()) / STEPS;
        }
    }
    const double updates = double(runs.size()) * STEPS;
    std::printf("%zu probe and path pairs, %d sun positions each, brightness %.3f to %.3f, average %.3f, %d clipped\n", runs.size(), STEPS, lowest, highest, average, clipped);
    std::printf("shadow rays per probe per update: one ray %.1f, four rays %.1f (%.2f times)\n\n", double(oneRays) / updates, double(fourRays) / updates, double(fourRays) / double(oneRays));

    const auto everything = [](const Run&) { return true; };
    const auto one = [](const Run& r) -> const Track& { return r.one; };
    auto print = [](const char* name, const Summary& s) {
        std::printf("  %-10s largest %.5f (%.2f%% of that light)  raw %.5f | mean %.6f  median %.6f  p95 %.6f  p99 %.6f | steps of 2%% or more: %.3f%%  largest share %.2f%%\n",
                    name, s.largest.size, s.largest.share * 100, s.raw, s.mean, s.half, s.p95, s.p99, s.noticeable * 100, s.share * 100);
    };
    std::printf("Jumps in Brightness between steps; raw is before scaling, the most any channel moved\n");
    const Summary hard = summarise(runs, one, everything);
    print("one ray", hard);
    const Jump& j = hard.largest;
    std::printf("  largest: street %d, path %d, step %d (sun %.1f degrees up), probe %.1f %.1f %.1f%s, brightness %.4f to %.4f\n\n", j.run->street + 1, j.run->path + 1, j.step,
                std::asin(sunAt(j.run->path, j.step).y) * 180 / PI, j.run->at.x, j.run->at.y, j.run->at.z, j.run->edge ? " by a shadow edge" : "",
                j.run->one[j.step].brightness, j.run->one[j.step + 1].brightness);

    bool passed = false;
    for (int k = 0; k < RADIUS_COUNT; k++) {
        const auto four = [k](const Run& r) -> const Track& { return r.four[k]; };
        const auto many = [k](const Run& r) -> const Track& { return r.reference[k]; };
        const Summary soft = summarise(runs, four, everything);
        std::printf("Radius %.2f degrees%s\n", RADII[k], SHIPPABLE[k] ? "" : " (for information)");
        print("four rays", soft);
        const auto sampled = [](const Run& r) { return r.sampled; };
        std::printf("  where 256 rays were traced too:\n");
        print("one ray", summarise(runs, one, sampled));
        print("four rays", summarise(runs, four, sampled));
        print("256 rays", summarise(runs, many, sampled));
        double oneError = 0, fourError = 0, oneWorst = 0, fourWorst = 0, settled = 0;
        std::vector<double> perProbe;
        for (const Run& run : runs) {
            double before = 0, after = 0;
            for (int i = 0; i < STEPS; i++) {
                if (i + 1 < STEPS) before = std::fmax(before, jumpAt(run.one, i)), after = std::fmax(after, jumpAt(run.four[k], i));
                if (!run.sampled) continue;
                const double a = std::fabs(run.one[i].brightness - run.reference[k][i].brightness), b = std::fabs(run.four[k][i].brightness - run.reference[k][i].brightness);
                oneError += a / referenced, fourError += b / referenced, oneWorst = std::fmax(oneWorst, a), fourWorst = std::fmax(fourWorst, b);
            }
            perProbe.push_back(cut(before, after));
            settled = std::fmax(settled, run.settled[k]);
        }
        std::printf("  error against 256 rays: one ray mean %.6f worst %.5f, four rays mean %.6f worst %.5f\n", oneError, oneWorst, fourError, fourWorst);
        std::printf("  256 against 1,024 rays at %.0f places: worst change %.6f\n", settledCount, settled);
        std::printf("  cut in each light's own largest jump: median %.1f%%, worst %.1f%%, best %.1f%%\n", percentile(perProbe, 0.5), percentile(perProbe, 0), percentile(perProbe, 1));
        std::printf("  cut in the largest jump: raw %.1f%%, as a share of brightness %.1f%%; by street and path:", cut(hard.raw, soft.raw), cut(hard.share, soft.share));
        for (int s = 0; s < streets; s++)
            for (int path = 0; path < 2; path++) {
                const auto here = [s, path](const Run& r) { return r.street == s && r.path == path; };
                std::printf(" %.1f%%", cut(summarise(runs, one, here).largest.size, summarise(runs, four, here).largest.size));
            }
        for (bool edge : {false, true}) {
            const auto here = [edge](const Run& r) { return r.edge == edge; };
            std::printf("%s %.1f%%", edge ? ", by shadow edges" : "; grid probes", cut(summarise(runs, one, here).largest.size, summarise(runs, four, here).largest.size));
        }
        const double saved = cut(hard.largest.size, soft.largest.size);
        const bool enough = saved >= 30, matters = hard.largest.share >= 0.02;
        std::printf("\n  largest jump cut by at least 30%%: %.1f%% %s; one-ray jump at least 2%% of brightness: %.2f%% %s\n\n", saved, enough ? "PASS" : "FAIL", hard.largest.share * 100, matters ? "PASS" : "FAIL");
        passed = passed || (SHIPPABLE[k] && enough && matters);
    }
    std::printf("%s  four rays %s the test\n", passed ? "PASS" : "FAIL", passed ? "pass" : "do not pass");
    return passed ? 0 : 1;
}
