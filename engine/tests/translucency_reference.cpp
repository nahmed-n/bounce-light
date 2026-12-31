// Checks the glow against a simulation of light scattering inside a solid.
//   translucency_reference <file from translucency_meshes.py> [paths per point]
//       [share of light kept per scatter] [baked masks]
// Baked masks are files called <this><mesh name>.bin: the bytes LightMasks.bake
// returned in Studio, unpacked. [share of light kept per scatter]
// Follows random paths through a cloudy material, as offline renderers do. The
// material is chosen so light fades by the same amount per stud as LightDepth.
// Light isn't bent at the surface, and the sky is left out.
#include "../kernels/bvh.h"
#include "shared.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <thread>

constexpr double PI = 3.14159265358979323846;
constexpr int POINTS = 1200;
static double ALBEDO = 0.95; // share of light that survives each scatter

struct Mesh {
    std::vector<vec3> points, normals; // normals are smoothed, one per point
    std::vector<double> uvs;           // two per texture point
    std::vector<int> corners, uvCorners;
    std::vector<Node> nodes;
    std::vector<Triangle> triangles;
};
struct Sample {
    vec3 at, face, smooth;
    double u, v;
};
struct Random { // one per thread
    uint64_t state;
    double operator()() {
        state += 0x9E3779B97F4A7C15ull;
        uint64_t z = state;
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
        return double((z ^ (z >> 31)) >> 11) * 0x1.0p-53;
    }
};

static vec3 unitOf(vec3 v) { return v * (1.0f / std::sqrt(dot(v, v))); }
static vec3 onBall(double a, double b) {
    const double y = 1 - 2 * a, ring = std::sqrt(std::fmax(0.0, 1 - y * y)), turn = 2 * PI * b;
    return {float(std::cos(turn) * ring), float(y), float(std::sin(turn) * ring)};
}

static void finish(Mesh& mesh);
static Mesh load(const std::vector<uint8_t>& raw) {
    uint32_t counts[3];
    std::memcpy(counts, raw.data(), 12);
    Mesh mesh;
    mesh.points.resize(counts[0]);
    std::memcpy(mesh.points.data(), raw.data() + 12, size_t(counts[0]) * 12);
    const uint8_t* faces = raw.data() + 12 + size_t(counts[0]) * 12 + size_t(counts[1]) * 4;
    for (uint32_t i = 0; i < counts[1] * 2; i++) {
        uint16_t value;
        std::memcpy(&value, faces - size_t(counts[1]) * 4 + size_t(i) * 2, 2);
        mesh.uvs.push_back(value / 65535.0);
    }
    for (uint32_t i = 0; i < counts[2] * 3; i++) {
        uint16_t pair[2];
        std::memcpy(pair, faces + size_t(i) * 4, 4);
        mesh.corners.push_back(pair[0]);
        mesh.uvCorners.push_back(pair[1]);
    }
    finish(mesh);
    return mesh;
}
static void finish(Mesh& mesh) {
    std::vector<vec3> corners;
    for (int point : mesh.corners) corners.push_back(mesh.points[point]);
    mesh.normals.assign(mesh.points.size(), vec3{0, 0, 0});
    const int count = int(corners.size() / 3);
    for (int t = 0; t < count; t++) {
        const vec3 facing = cross(corners[t * 3 + 1] - corners[t * 3], corners[t * 3 + 2] - corners[t * 3]);
        for (int k = 0; k < 3; k++) mesh.normals[mesh.corners[t * 3 + k]] = mesh.normals[mesh.corners[t * 3 + k]] + facing;
    }
    for (vec3& n : mesh.normals) n = unitOf(n);
    std::vector<vec3> centres(count);
    std::vector<int> order(count);
    std::vector<Job> jobs(128);
    std::vector<Pause> pause(1);
    mesh.nodes.resize(size_t(count) * 2);
    mesh.triangles.resize(count);
    prepare({corners.data()}, {centres.data()}, {order.data()}, 0, count);
    Progress progress = begin({jobs.data()}, {pause.data()}, count);
    while (progress.waiting > 0)
        progress = buildSome({corners.data()}, {centres.data()}, {order.data()}, {mesh.nodes.data()}, {jobs.data()}, {pause.data()}, progress.waiting, progress.nodeCount, 5000);
    pack({corners.data()}, {order.data()}, {mesh.triangles.data()}, 0, count);
}

// Spread evenly over the surface, so big triangles get more
static std::vector<Sample> choosePoints(const Mesh& mesh, float gap) {
    std::vector<double> total;
    double sum = 0;
    for (size_t t = 0; t < mesh.corners.size(); t += 3) {
        const vec3 a = mesh.points[mesh.corners[t]];
        const vec3 n = cross(mesh.points[mesh.corners[t + 1]] - a, mesh.points[mesh.corners[t + 2]] - a);
        total.push_back(sum += std::sqrt(dot(n, n)));
    }
    Random next{7};
    std::vector<Sample> out;
    for (int i = 0; i < POINTS; i++) {
        const size_t t = (std::lower_bound(total.begin(), total.end(), next() * sum) - total.begin()) * 3;
        float s = float(next()), u = float(next());
        if (s + u > 1) s = 1 - s, u = 1 - u;
        const int ia = mesh.corners[t], ib = mesh.corners[t + 1], ic = mesh.corners[t + 2];
        const vec3 a = mesh.points[ia], ab = mesh.points[ib] - a, ac = mesh.points[ic] - a;
        const vec3 face = unitOf(cross(ab, ac));
        const vec3 smooth = unitOf(mesh.normals[ia] * (1 - s - u) + mesh.normals[ib] * s + mesh.normals[ic] * u);
        double at[2] = {0, 0};
        for (int k = 0; k < 2; k++)
            at[k] = mesh.uvs[mesh.uvCorners[t] * 2 + k] * (1 - s - u) + mesh.uvs[mesh.uvCorners[t + 1] * 2 + k] * s + mesh.uvs[mesh.uvCorners[t + 2] * 2 + k] * u;
        out.push_back({a + ab * s + ac * u - face * gap, face, smooth, at[0], at[1]});
    }
    return out;
}

static Thickness through(Mesh& mesh, vec3 from, vec3 direction) { return thickness({mesh.nodes.data()}, {mesh.triangles.data()}, from, direction); }

// Our first version: thickness only, averaged over directions into the solid
static double thicknessGlow(Mesh& mesh, const Sample& p, double depth) {
    double total = 0, weights = 0;
    for (int i = 0; i < 64; i++) {
        const double y = 1 - (i + 0.5) * 2 / 64, ring = std::sqrt(1 - y * y), turn = i * 2.399963229728653;
        const vec3 d{float(std::cos(turn) * ring), float(y), float(std::sin(turn) * ring)};
        const double weight = -dot(d, p.smooth);
        if (weight <= 0 || dot(d, p.face) >= 0) continue;
        const Thickness t = through(mesh, p.at, d);
        if (t.exits != 1) continue;
        total += std::exp(-t.distance / depth) * weight;
        weights += weight;
    }
    return weights > 0 ? total / weights : 0;
}
// Tracing towards the sun while the game runs
static double sunGlow(Mesh& mesh, const Sample& p, vec3 sun, double depth) {
    if (dot(p.face, sun) >= 0) return 0;
    const Thickness t = through(mesh, p.at, sun);
    return t.exits == 1 ? std::exp(-t.distance / depth) : 0;
}

// Light leaving a point after scattering inside, for sunlight of strength 1
static double scatteredLight(Mesh& mesh, const Sample& p, vec3 sun, double depth, int paths, Random& next) {
    // Diffusion theory: light fades by e every 1 / sqrt(3 * absorb * all) studs
    const double all = 1 / (depth * std::sqrt(3 * (1 - ALBEDO)));
    double sum = 0;
    for (int path = 0; path < paths; path++) {
        vec3 at = p.at, direction = unitOf(onBall(next(), next()) * 0.9999f - p.face); // cosine spread, inwards
        double left = 1;
        while (true) {
            const float step = float(-std::log(1 - next()) / all);
            const Hit wall = trace({mesh.nodes.data()}, {mesh.triangles.data()}, at, direction, step, false);
            if (wall.triangle >= 0) break; // left the solid
            at = at + direction * step;
            left *= ALBEDO;
            const Thickness out = through(mesh, at, sun);
            if (out.exits != 1) break; // clipped an edge
            sum += left * std::exp(-out.distance * all) / 4; // pi for the cosine spread over 4 pi for the scatter
            if (left < 0.05) {
                if (next() > 0.5) break;
                left *= 2;
            }
            direction = onBall(next(), next());
        }
    }
    return sum / paths;
}

// One mask per sun direction, baked ahead of time and blended for the real sun.
// Nothing is traced in the game. The directions are spread evenly over a ball.
static double blendedGlow(Mesh& mesh, const Sample& p, vec3 sun, double depth, int directions) {
    const double spacing = std::sqrt(4 * PI / directions), narrow = std::cos(std::fmin(spacing * 1.15, PI / 2));
    double total = 0, weights = 0;
    for (int i = 0; i < directions; i++) {
        const double y = 1 - (i + 0.5) * 2 / directions, ring = std::sqrt(1 - y * y), turn = i * 2.399963229728653;
        const vec3 d{float(std::cos(turn) * ring), float(y), float(std::sin(turn) * ring)};
        double weight = dot(d, sun) - narrow;
        if (weight <= 0) continue;
        weight *= weight;
        total += sunGlow(mesh, p, d, depth) * weight;
        weights += weight;
    }
    return weights > 0 ? total / weights : 0;
}

// The same, but read from the masks made in Studio, the way the game does
static double gameGlow(const std::vector<uint8_t>& masks, const Sample& p, vec3 sun) {
    const int size = int(std::lround(std::sqrt(masks.size() / 32.0)));
    const double x = std::clamp(p.u * size - 0.5, 0.0, size - 1.0), y = std::clamp(p.v * size - 0.5, 0.0, size - 1.0);
    const int left = std::min(int(x), size - 2), top = std::min(int(y), size - 2);
    const double fx = x - left, fy = y - top, narrow = std::cos(std::sqrt(4 * PI / 32) * 1.15);
    double total = 0, weights = 0;
    for (int i = 0; i < 32; i++) {
        const double h = 1 - (i + 0.5) * 2 / 32, ring = std::sqrt(1 - h * h), turn = i * 2.399963229728653;
        double weight = dot(vec3{float(std::cos(turn) * ring), float(h), float(std::sin(turn) * ring)}, sun) - narrow;
        if (weight <= 0) continue;
        weight *= weight;
        const uint8_t* m = &masks[size_t(i) * size * size + top * size + left];
        total += weight * ((m[0] * (1 - fx) + m[1] * fx) * (1 - fy) + (m[size] * (1 - fx) + m[size + 1] * fx) * fy) / 255;
        weights += weight;
    }
    return total / weights;
}

// A thick block lit from straight above has a known answer: Chandrasekhar's
// H function gives the share of light that comes back out
static bool checkKnownAnswer(int paths) {
    Mesh box;
    for (int i = 0; i < 8; i++) box.points.push_back({i & 1 ? 20.0f : -20.0f, i & 2 ? 20.0f : -20.0f, i & 4 ? 20.0f : -20.0f});
    box.corners = {0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4, 2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5};
    finish(box);
    bool pass = true;
    const double usual = ALBEDO;
    for (double albedo : {0.8, 0.95, 0.99}) {
        ALBEDO = albedo;
        double h[200], mu[200];
        for (int i = 0; i < 200; i++) mu[i] = (i + 0.5) / 200, h[i] = 1;
        auto solve = [&](double at) {
            double sum = 0;
            for (int j = 0; j < 200; j++) sum += mu[j] * h[j] / (at + mu[j]) / 200;
            return 1 / (std::sqrt(1 - albedo) + albedo / 2 * sum);
        };
        for (int round = 0; round < 300; round++)
            for (int i = 0; i < 200; i++) h[i] = (h[i] + solve(mu[i])) / 2;
        const double exact = 1 - solve(1) * std::sqrt(1 - albedo);
        Random next{99};
        const Sample top{{1, 19.999f, 2}, {0, 1, 0}, {0, 1, 0}, 0, 0};
        const double ours = scatteredLight(box, top, {0, 1, 0}, 0.4, paths, next);
        const bool good = std::fabs(ours - exact) < 0.02 * exact;
        pass = pass && good;
        std::printf("%s  known answer, %.0f%% scattering: %.4f, exact %.4f\n", good ? "PASS" : "FAIL", albedo * 100, ours, exact);
    }
    ALBEDO = usual;
    return pass;
}

struct Fit {
    double scale, error, match;
};
// The best single strength for the whole object, the average error left over
// as a share of the average true glow, and how well the pattern matches (1 is perfect)
static Fit fit(const std::vector<double>& ours, const std::vector<double>& real) {
    double xy = 0, xx = 0, mx = 0, my = 0;
    const double n = double(ours.size());
    for (size_t i = 0; i < ours.size(); i++) xy += ours[i] * real[i], xx += ours[i] * ours[i], mx += ours[i] / n, my += real[i] / n;
    Fit f{xy / xx, 0, 0};
    double cxy = 0, cxx = 0, cyy = 0;
    for (size_t i = 0; i < ours.size(); i++) {
        f.error += std::fabs(ours[i] * f.scale - real[i]) / n / my;
        cxy += (ours[i] - mx) * (real[i] - my), cxx += (ours[i] - mx) * (ours[i] - mx), cyy += (real[i] - my) * (real[i] - my);
    }
    f.match = cxx > 0 ? cxy / std::sqrt(cxx * cyy) : 0;
    return f;
}

int main(int argc, char** argv) {
    if (argc < 2) return std::fprintf(stderr, "usage: translucency_reference <mesh file> [paths]\n"), 2;
    const int paths = argc > 2 ? std::atoi(argv[2]) : 1000;
    std::ifstream file(argv[1], std::ios::binary);
    const std::string text((std::istreambuf_iterator<char>(file)), {});
    if (argc > 3) ALBEDO = std::atof(argv[3]);
    if (!checkKnownAnswer(200000)) return 1;
    const double angles[5] = {0, 45, 90, 135, 180};
    for (const char* name : {"Candle", "Leaf", "Statue"}) {
        const std::string mark = std::string("--@@MESH ") + name + "\n";
        const std::vector<uint8_t> raw = decode64(between(text, mark, "\n"));
        if (raw.empty()) return std::printf("no mesh called %s\n", name), 1;
        Mesh mesh = load(raw);
        const double depth = std::string(name) == "Leaf" ? 0.1 : 0.8;
        const std::vector<Sample> points = choosePoints(mesh, 0.003f);
        // Low sun from four sides and a high one. The leaf lies flat, so it is lit from below and above too.
        std::vector<vec3> suns;
        for (int k = 0; k < 4; k++) suns.push_back(unitOf({float(std::cos(k * PI / 2 + 0.4)), 0.35f, float(std::sin(k * PI / 2 + 0.4))}));
        suns.push_back(unitOf({0.3f, 1, 0.2f}));
        if (depth < 0.5) suns.push_back(unitOf({0.3f, -1, 0.2f}));

        std::vector<uint8_t> masks;
        if (argc > 4) {
            std::ifstream saved(std::string(argv[4]) + name + ".bin", std::ios::binary);
            masks.assign(std::istreambuf_iterator<char>(saved), {});
        }
        const size_t cells = points.size() * suns.size();
        std::vector<double> real(cells), again(cells), thick(cells), traced(cells), blend8(cells), blend16(cells), blend32(cells), blend64(cells);
        const int workers = std::max(1, int(std::thread::hardware_concurrency()) / 2); // leave the computer usable
        std::vector<std::thread> threads;
        for (int w = 0; w < workers; w++)
            threads.emplace_back([&, w] {
                for (size_t i = w; i < cells; i += workers) {
                    const Sample& p = points[i / suns.size()];
                    const vec3 sun = suns[i % suns.size()];
                    Random next{i * 7919 + 1};
                    real[i] = scatteredLight(mesh, p, sun, depth, paths, next);
                    again[i] = scatteredLight(mesh, p, sun, depth, paths, next);
                    thick[i] = thicknessGlow(mesh, p, depth);
                    traced[i] = sunGlow(mesh, p, sun, depth);
                    blend8[i] = blendedGlow(mesh, p, sun, depth, 8), blend16[i] = blendedGlow(mesh, p, sun, depth, 16);
                    blend32[i] = blendedGlow(mesh, p, sun, depth, 32), blend64[i] = blendedGlow(mesh, p, sun, depth, 64);
                }
            });
        for (std::thread& t : threads) t.join();

        // Only the side facing away from the sun: Roblox already lights the other side
        std::vector<double> game, truth, first, second, a, b, flat, b8, b16, b32, b64;
        for (size_t i = 0; i < cells; i++) {
            if (dot(points[i / suns.size()].face, suns[i % suns.size()]) >= 0) continue;
            truth.push_back((real[i] + again[i]) / 2), first.push_back(real[i]), second.push_back(again[i]);
            b8.push_back(blend8[i]), b16.push_back(blend16[i]), b32.push_back(blend32[i]), b64.push_back(blend64[i]);
            if (!masks.empty()) game.push_back(gameGlow(masks, points[i / suns.size()], suns[i % suns.size()]));
            a.push_back(thick[i]), b.push_back(traced[i]), flat.push_back(1);
        }
        std::printf("%s: %zu shaded points\n", name, truth.size());
        const Fit noise = fit(second, first), fa = fit(a, truth), fb = fit(b, truth), fc = fit(flat, truth);
        std::printf("  simulation against itself   error %3.0f%%  match %.2f\n", noise.error * 100, noise.match);
        if (!game.empty()) {
            const Fit f = fit(game, truth);
            std::printf("  THE GAME'S OWN MASKS        error %3.0f%%  match %.2f  strength %.3f\n", f.error * 100, f.match, f.scale);
        }
        std::printf("  one thickness mask          error %3.0f%%  match %.2f  strength %.3f\n", fa.error * 100, fa.match, fa.scale);
        std::printf("  traced towards the sun      error %3.0f%%  match %.2f  strength %.3f\n", fb.error * 100, fb.match, fb.scale);
        const char* labels[4] = {" 8", "16", "32", "64"};
        const std::vector<double>* sets[4] = {&b8, &b16, &b32, &b64};
        for (int k = 0; k < 4; k++) {
            const Fit f = fit(*sets[k], truth);
            std::printf("  blend of %s baked suns     error %3.0f%%  match %.2f  strength %.3f\n", labels[k], f.error * 100, f.match, f.scale);
        }
        std::printf("  same glow everywhere        error %3.0f%%\n", fc.error * 100);

        // How strong the whole object should glow from each camera angle, if the
        // sunny side should get none, compared with looking straight at the sun
        double best[5], from0 = 1;
        std::printf("  best strength by camera angle from the sun:");
        for (int k = 0; k < 5; k++) {
            double xy = 0, xx = 0;
            for (size_t s = 0; s < suns.size(); s++) {
                const vec3 sun = suns[s], side = unitOf(cross(sun, absf(sun.y) < 0.9f ? vec3{0, 1, 0} : vec3{1, 0, 0})), up = cross(side, sun);
                for (int turn = 0; turn < 8; turn++) {
                    const double swing = angles[k] * PI / 180, spin = turn * PI / 4;
                    const vec3 away = side * float(std::cos(spin)) + up * float(std::sin(spin));
                    const vec3 toCamera = sun * float(-std::cos(swing)) + away * float(std::sin(swing));
                    for (size_t i = 0; i < points.size(); i++) {
                        const double seen = dot(points[i].face, toCamera); // how large the point looks
                        if (seen <= 0) continue;
                        const size_t cell = i * suns.size() + s;
                        const double want = dot(points[i].face, sun) < 0 ? (real[cell] + again[cell]) / 2 : 0;
                        xy += thick[cell] * want * seen, xx += thick[cell] * thick[cell] * seen;
                    }
                }
            }
            best[k] = xy / xx;
            if (k == 0) from0 = best[0];
            std::printf(" %.0f deg %.2f", angles[k], best[k] / from0);
        }
        std::printf("\n");
    }
    return 0;
}
