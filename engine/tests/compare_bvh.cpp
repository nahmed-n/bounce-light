// Compares the whole ray tracer: C++ against Luau, on one shared scene.
//   compare_bvh <file holding the Studio test output>
// Each side builds its own tree. Tree order may differ, so triangles are
// compared by their number in the input.
#include "../kernels/bvh.h"
#include "shared.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>

constexpr int TRIANGLES = 20000;
constexpr int RAYS = 100000;
constexpr int CHECKED = 10000; // rays also tested against every triangle in double precision

// Keep in step with BvhTest.luau
static std::vector<float> makeScene() {
    std::vector<float> out;
    state = 4004;
    const double ground[18] = {-200, 0, -200, 200, 0, 200, 200, 0, -200, -200, 0, -200, -200, 0, 200, 200, 0, 200};
    for (double value : ground) out.push_back(float(value));
    for (int i = 2; i < TRIANGLES; i++) {
        double x = range(-150, 150), y = range(0, 60), z = range(-150, 150);
        for (int corner = 0; corner < 3; corner++) {
            double dx = range(-5, 5), dy = range(-5, 5), dz = range(-5, 5);
            out.push_back(float(x + dx));
            out.push_back(float(y + dy));
            out.push_back(float(z + dz));
        }
    }
    return out;
}
static std::vector<float> makeRays() {
    std::vector<float> out;
    state = 5005;
    for (int i = 0; i < RAYS; i++) {
        double origin[3] = {0, 0, 0}, direction[3] = {0, 0, 0};
        origin[0] = range(-150, 150);
        origin[1] = range(1, 70);
        origin[2] = range(-150, 150);
        for (double& d : direction) d = range(-1, 1);
        double length = std::sqrt(direction[0] * direction[0] + direction[1] * direction[1] + direction[2] * direction[2]);
        for (double o : origin) out.push_back(float(o));
        for (double d : direction) out.push_back(float(d / length));
    }
    return out;
}

struct Exact {
    double distance, margin;
};
// One triangle in double precision; margin is how close the call was
static Exact exact(const float* c, const float* ray) {
    const double inf = std::numeric_limits<double>::infinity();
    double o[3], d[3], a[3], e1[3], e2[3], p[3], q[3], s[3];
    for (int k = 0; k < 3; k++) {
        o[k] = ray[k], d[k] = ray[k + 3], a[k] = c[k];
        e1[k] = double(c[k + 3]) - a[k], e2[k] = double(c[k + 6]) - a[k], s[k] = o[k] - a[k];
    }
    auto cross3 = [](const double* u, const double* v, double* r) {
        r[0] = u[1] * v[2] - u[2] * v[1], r[1] = u[2] * v[0] - u[0] * v[2], r[2] = u[0] * v[1] - u[1] * v[0];
    };
    auto dot3 = [](const double* u, const double* v) { return u[0] * v[0] + u[1] * v[1] + u[2] * v[2]; };
    cross3(d, e2, p);
    double det = dot3(e1, p);
    if (det == 0) return {inf, 0};
    cross3(s, e1, q);
    double u = dot3(s, p) / det, v = dot3(d, q) / det, t = dot3(e2, q) / det;
    double inside = std::fmin(std::fmin(u, v), 1 - u - v);
    return {inside >= 0 && t > 0 ? t : inf, std::fmin(std::fabs(inside), std::fabs(t))};
}

int main(int argc, char** argv) {
    if (argc != 2) return std::fprintf(stderr, "usage: compare_bvh <file>\n"), 2;
    std::ifstream file(argv[1], std::ios::binary);
    const std::string text((std::istreambuf_iterator<char>(file)), {});
    std::vector<float> scene = makeScene(), rays = makeRays();
    const uint32_t mine = checksum(scene) ^ checksum(rays);
    const uint32_t theirs = uint32_t(std::strtoul(between(text, "<sum>", "</sum>").c_str(), nullptr, 10));
    const std::vector<uint8_t> raw = decode64(between(text, "<data>", "</data>"));
    if (raw.size() != size_t(RAYS) * 8) return std::printf("FAIL, got %zu result bytes, want %d\n", raw.size(), RAYS * 8), 1;
    if (mine != theirs) return std::printf("FAIL, inputs differ\n"), 1;
    std::vector<float> luauDistance(RAYS);
    std::vector<int> luauTriangle(RAYS);
    std::memcpy(luauDistance.data(), raw.data(), size_t(RAYS) * 4);
    std::memcpy(luauTriangle.data(), raw.data() + size_t(RAYS) * 4, size_t(RAYS) * 4);

    auto now = [] { return std::chrono::steady_clock::now(); };
    auto ms = [](auto from, auto to) { return std::chrono::duration<double, std::milli>(to - from).count(); };
    View<vec3> corners{reinterpret_cast<vec3*>(scene.data())};
    std::vector<vec3> centres(TRIANGLES);
    std::vector<int> order(TRIANGLES);
    std::vector<Node> nodes(TRIANGLES * 2);
    std::vector<Triangle> triangles(TRIANGLES);
    auto start = now();
    std::vector<Job> jobs(128);
    std::vector<Pause> pause(1);
    prepare(corners, {centres.data()}, {order.data()}, 0, TRIANGLES);
    Progress progress = begin({jobs.data()}, {pause.data()}, TRIANGLES);
    while (progress.waiting > 0)
        progress = buildSome(corners, {centres.data()}, {order.data()}, {nodes.data()}, {jobs.data()}, {pause.data()}, progress.waiting,
                             progress.nodeCount, 5000);
    const int nodeCount = progress.nodeCount;
    pack(corners, {order.data()}, {triangles.data()}, 0, TRIANGLES);
    const double buildTime = ms(start, now());
    std::vector<Hit> hits(RAYS);
    start = now();
    for (int i = 0; i < RAYS; i++) {
        const float* r = &rays[size_t(i) * 6];
        hits[i] = trace({nodes.data()}, {triangles.data()}, {r[0], r[1], r[2]}, {r[3], r[4], r[5]}, 5000, false);
        if (hits[i].triangle >= 0) hits[i].triangle = order[hits[i].triangle];
    }
    const double traceTime = ms(start, now());

    int hit = 0, sameTriangle = 0, identical = 0, edge = 0, wrong = 0;
    double worst = 0;
    for (int i = 0; i < RAYS; i++) {
        const float* ray = &rays[size_t(i) * 6];
        hit += hits[i].triangle >= 0;
        sameTriangle += hits[i].triangle == luauTriangle[i];
        identical += hits[i].distance == luauDistance[i];
        if (close(hits[i].distance, luauDistance[i])) {
            if (hits[i].triangle >= 0) worst = std::fmax(worst, std::fabs(double(hits[i].distance) - luauDistance[i]));
            continue;
        }
        // One side hit something nearer. Fair only if the ray just clipped its edge.
        const int nearer = hits[i].distance < luauDistance[i] ? hits[i].triangle : luauTriangle[i];
        (exact(&scene[size_t(nearer) * 9], ray).margin < 1e-4 ? edge : wrong)++;
    }
    int cppWrong = 0, luauWrong = 0;
    for (int i = 0; i < CHECKED; i++) {
        double best = std::numeric_limits<double>::infinity();
        for (int t = 0; t < TRIANGLES; t++) best = std::fmin(best, exact(&scene[size_t(t) * 9], &rays[size_t(i) * 6]).distance);
        cppWrong += !close(best, hits[i].distance);
        luauWrong += !close(best, luauDistance[i]);
    }
    const bool pass = wrong == 0 && edge <= 5 && cppWrong <= 1 && luauWrong <= 1;
    std::printf("%s  %d triangles, %d nodes, %d rays, %d hits\n", pass ? "PASS" : "FAIL", TRIANGLES, nodeCount, RAYS, hit);
    std::printf("  same triangle %d, identical distance %d, worst gap %.3g studs\n", sameTriangle, identical, worst);
    std::printf("  disagreements: %d on a triangle's edge, %d unexplained\n", edge, wrong);
    std::printf("  against every triangle in double precision (%d rays): C++ wrong %d, Luau wrong %d\n", CHECKED, cppWrong, luauWrong);
    std::printf("  C++ build %.1f ms, trace %.2f us/ray\n", buildTime, traceTime * 1000 / RAYS);
    return pass ? 0 : 1;
}
