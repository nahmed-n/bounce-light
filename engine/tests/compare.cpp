// Compares the Luau kernels with the C++ ones, ray by ray.
//   compare <sphere|box|triangle> <file holding the Studio test output>
// Both sides build the same rays from the same integer generator, so only the
// results have to be passed across. A checksum proves the inputs match.
#include "../kernels/intersect.h"
#include "shared.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

constexpr int RAYS = 100000;

// ---------- shared inputs (keep in step with KernelTest.luau) ----------
static int makeInputs(const std::string& kind, std::vector<float>& out) {
    const int stride = kind == "sphere" ? 10 : kind == "box" ? 12 : 15;
    out.assign(size_t(RAYS) * stride, 0);
    state = kind == "sphere" ? 1001 : kind == "box" ? 2002 : 3003;
    for (int i = 0; i < RAYS; i++) {
        float* to = &out[size_t(i) * stride];
        double shape[9], centre[3], reach;
        for (double& c : centre) c = range(-64, 64);
        if (kind == "sphere") {
            double radius = range(1, 17);
            for (int k = 0; k < 3; k++) shape[k] = centre[k];
            shape[3] = radius;
            reach = radius;
        } else if (kind == "box") {
            for (int k = 0; k < 3; k++) {
                double half = range(0.5, 16);
                shape[k] = centre[k] - half;
                shape[k + 3] = centre[k] + half;
            }
            reach = 12;
        } else {
            for (int k = 0; k < 3; k++) shape[k] = centre[k] + range(-12, 12);
            for (int k = 0; k < 3; k++) shape[k + 3] = centre[k] + range(-12, 12) - shape[k];
            for (int k = 0; k < 3; k++) shape[k + 6] = centre[k] + range(-12, 12) - shape[k];
            reach = 5;
        }
        double target[3], origin[3], direction[3];
        for (int k = 0; k < 3; k++) target[k] = centre[k] + range(-reach, reach);
        for (double& o : origin) o = range(-64, 64);
        if (i % 64 == 0) { // some rays run exactly along an axis
            int axis = (i / 64) % 3;
            for (int k = 0; k < 3; k++) {
                direction[k] = k == axis ? 1 : 0;
                origin[k] = target[k] - direction[k] * 40;
            }
        } else {
            for (int k = 0; k < 3; k++) direction[k] = target[k] - origin[k];
            double length = std::sqrt(direction[0] * direction[0] + direction[1] * direction[1] + direction[2] * direction[2]);
            for (double& d : direction) d /= length;
        }
        for (int k = 0; k < 3; k++) to[k] = float(origin[k]);
        for (int k = 0; k < 3; k++) to[k + 3] = float(direction[k]);
        for (int k = 0; k < stride - 6; k++) to[k + 6] = float(shape[k]);
    }
    return stride;
}

// ---------- how close a ray passes to the shape's edge, in double precision ----------
struct Exact {
    double distance; // infinity for a miss
    double margin;   // small when hit or miss is a coin toss
};
static double dot3(const double* a, const double* b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
static void cross3(const double* a, const double* b, double* r) {
    r[0] = a[1] * b[2] - a[2] * b[1];
    r[1] = a[2] * b[0] - a[0] * b[2];
    r[2] = a[0] * b[1] - a[1] * b[0];
}

static Exact exact(const std::string& kind, const float* in) {
    const double inf = std::numeric_limits<double>::infinity();
    double o[3], d[3], a[9];
    for (int k = 0; k < 3; k++) o[k] = in[k], d[k] = in[k + 3];
    int count = kind == "sphere" ? 4 : kind == "box" ? 6 : 9;
    for (int k = 0; k < count; k++) a[k] = in[k + 6];
    if (kind == "sphere") {
        double s[3] = {o[0] - a[0], o[1] - a[1], o[2] - a[2]};
        double b = dot3(s, d), dd = dot3(d, d);
        double off[3] = {s[0] - d[0] * b / dd, s[1] - d[1] * b / dd, s[2] - d[2] * b / dd};
        double gap = a[3] - std::sqrt(dot3(off, off)); // how far inside the outline
        if (gap < 0) return {inf, -gap};
        double t = (-b - std::sqrt((a[3] * a[3] - dot3(off, off)) * dd)) / dd;
        return {t > 0 ? t : inf, std::fmin(gap, std::fabs(t))};
    }
    if (kind == "box") {
        double enter = 0, leave = inf, side = inf;
        for (int k = 0; k < 3; k++) {
            if (d[k] == 0) {
                double depth = std::fmin(o[k] - a[k], a[k + 3] - o[k]);
                side = std::fmin(side, std::fabs(depth));
                if (depth < 0) leave = -inf;
                continue;
            }
            double t1 = (a[k] - o[k]) / d[k], t2 = (a[k + 3] - o[k]) / d[k];
            enter = std::fmax(enter, std::fmin(t1, t2));
            leave = std::fmin(leave, std::fmax(t1, t2));
        }
        return {enter <= leave ? enter : inf, std::fmin(side, std::fabs(leave - enter))};
    }
    double p[3], q[3], s[3] = {o[0] - a[0], o[1] - a[1], o[2] - a[2]};
    cross3(d, a + 6, p);
    double det = dot3(a + 3, p);
    if (det == 0) return {inf, 0};
    cross3(s, a + 3, q);
    double u = dot3(s, p) / det, v = dot3(d, q) / det, t = dot3(a + 6, q) / det;
    double inside = std::fmin(std::fmin(u, v), 1 - u - v);
    return {inside >= 0 && t > 0 ? t : inf, std::fmin(std::fabs(inside), std::fabs(t))};
}

static float run(const std::string& kind, const float* in) {
    vec3 o{in[0], in[1], in[2]}, d{in[3], in[4], in[5]}, a{in[6], in[7], in[8]};
    if (kind == "sphere") return hitSphere(o, d, a, in[9]);
    vec3 b{in[9], in[10], in[11]};
    if (kind == "box") return hitBox(o, inverseDirection(d), a, b);
    return hitTriangle(o, d, a, b, {in[12], in[13], in[14]});
}

int main(int argc, char** argv) {
    if (argc != 3) return std::fprintf(stderr, "usage: compare <sphere|box|triangle> <file>\n"), 2;
    const std::string kind = argv[1];
    std::ifstream file(argv[2], std::ios::binary);
    const std::string text((std::istreambuf_iterator<char>(file)), {});

    std::vector<float> inputs;
    const int stride = makeInputs(kind, inputs);
    const uint32_t mine = checksum(inputs);
    const uint32_t theirs = uint32_t(std::strtoul(between(text, "<sum>", "</sum>").c_str(), nullptr, 10));
    const std::vector<uint8_t> raw = decode64(between(text, "<data>", "</data>"));
    if (raw.size() != size_t(RAYS) * 4) return std::printf("%s: FAIL, got %zu result bytes, want %d\n", kind.c_str(), raw.size(), RAYS * 4), 1;
    if (mine != theirs) return std::printf("%s: FAIL, inputs differ (%u / %u)\n", kind.c_str(), mine, theirs), 1;
    std::vector<float> luau(RAYS);
    std::memcpy(luau.data(), raw.data(), raw.size());

    std::vector<float> cpp(RAYS);
    auto start = std::chrono::steady_clock::now();
    for (int repeat = 0; repeat < 20; repeat++)
        for (int i = 0; i < RAYS; i++) cpp[i] = run(kind, &inputs[size_t(i) * stride]);
    double nanoseconds = std::chrono::duration<double, std::nano>(std::chrono::steady_clock::now() - start).count() / (20.0 * RAYS);

    int hits = 0, identical = 0, far = 0, flips = 0, cppWrong = 0, luauWrong = 0;
    double worst = 0, worstMargin = 0, worstFlip = 0;
    for (int i = 0; i < RAYS; i++) {
        const Exact truth = exact(kind, &inputs[size_t(i) * stride]);
        hits += !std::isinf(cpp[i]);
        identical += cpp[i] == luau[i];
        cppWrong += !close(truth.distance, cpp[i]);
        luauWrong += !close(truth.distance, luau[i]);
        if (std::isinf(cpp[i]) != std::isinf(luau[i])) {
            flips++;
            worstFlip = std::fmax(worstFlip, truth.margin);
        } else if (!std::isinf(cpp[i])) {
            double gap = std::fabs(double(cpp[i]) - luau[i]);
            if (gap > worst) worst = gap, worstMargin = truth.margin;
            far += !close(cpp[i], luau[i]);
        }
    }
    const bool pass = far == 0 && worstFlip < 1e-4;
    std::printf("%-8s %s  rays %d  hits %d  bit-identical %d  over tolerance %d  worst gap %.3g (edge margin %.3g)\n", kind.c_str(),
                pass ? "PASS" : "FAIL", RAYS, hits, identical, far, worst, worstMargin);
    std::printf("         hit/miss disagreements %d (farthest from an edge %.3g)  off from exact: C++ %d, Luau %d  C++ %.1f ns/ray\n", flips,
                worstFlip, cppWrong, luauWrong, nanoseconds);
    return pass ? 0 : 1;
}
