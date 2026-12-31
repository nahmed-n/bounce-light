// Checks how much solid a ray passes through: C++ against Luau, against every
// triangle in double precision, and against the exact answer for a sphere.
//   compare_thickness <file holding the Studio test output>
#include "../kernels/bvh.h"
#include "shared.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>

constexpr int RAYS = 100000;
constexpr int CHECKED = 10000; // rays also tested against every triangle
constexpr double RADIUS = 5;
constexpr double GAP = 0.01; // rays start this far under the surface

struct Vec {
    double x, y, z;
};
static Vec operator-(Vec a, Vec b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
static double dot(Vec a, Vec b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static Vec cross(Vec a, Vec b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }

// Keep the shapes and rays in step with ThicknessTest.luau.
// A cube blown up into a ball, or into a jack with six arms. Only uses sums and
// square roots, so both languages get the same bits.
static void addPoint(std::vector<float>& out, bool jack, int side, int axis, double u, double v) {
    double c[3];
    c[axis] = side;
    c[(axis + 1) % 3] = u;
    c[(axis + 2) % 3] = v;
    const double length = std::sqrt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]);
    const double x = c[0] / length, y = c[1] / length, z = c[2] / length;
    const double arms = x * x * x * x + y * y * y * y + z * z * z * z;
    const double radius = jack ? 6 * arms * arms : RADIUS;
    out.push_back(float(x * radius));
    out.push_back(float(y * radius));
    out.push_back(float(z * radius));
}
static std::vector<float> makeShape(bool jack, int n) {
    std::vector<float> out;
    for (int axis = 0; axis < 3; axis++)
        for (int side = -1; side <= 1; side += 2)
            for (int i = 0; i < n; i++)
                for (int j = 0; j < n; j++) {
                    const double u0 = 2.0 * i / n - 1, u1 = 2.0 * (i + 1) / n - 1;
                    const double v0 = 2.0 * j / n - 1, v1 = 2.0 * (j + 1) / n - 1;
                    const double us[6] = {u0, u1, u1, u0, u1, u0}, vs[6] = {v0, v0, v1, v0, v1, v1};
                    for (int k = 0; k < 6; k++) {
                        const int from = side > 0 ? k : k / 3 * 3 + 2 - k % 3; // always face outwards
                        addPoint(out, jack, side, axis, us[from], vs[from]);
                    }
                }
    return out;
}
static std::vector<float> makeRays(const std::vector<float>& shape) {
    std::vector<float> out;
    state = 6006;
    const int count = int(shape.size() / 9);
    for (int i = 0; i < RAYS; i++) {
        const float* c = &shape[size_t(std::floor(unit() * count)) * 9];
        double s = unit(), t = unit();
        if (s + t > 1) s = 1 - s, t = 1 - t;
        const Vec a{c[0], c[1], c[2]};
        const Vec e1 = Vec{c[3], c[4], c[5]} - a, e2 = Vec{c[6], c[7], c[8]} - a;
        const Vec n = cross(e1, e2);
        const double length = std::sqrt(dot(n, n));
        double d[3];
        for (double& value : d) value = range(-1, 1);
        double size = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
        if (d[0] * n.x + d[1] * n.y + d[2] * n.z > 0) size = -size; // always point inwards
        out.push_back(float(a.x + e1.x * s + e2.x * t - n.x / length * GAP));
        out.push_back(float(a.y + e1.y * s + e2.y * t - n.y / length * GAP));
        out.push_back(float(a.z + e1.z * s + e2.z * t - n.z / length * GAP));
        for (double value : d) out.push_back(float(value / size));
    }
    return out;
}

struct Exact {
    double distance;
    int exits, crossings;
};
static Exact everyTriangle(const std::vector<float>& shape, const float* ray) {
    const Vec o{ray[0], ray[1], ray[2]}, d{ray[3], ray[4], ray[5]};
    Exact result{0, 0, 0};
    for (size_t at = 0; at < shape.size(); at += 9) {
        const float* c = &shape[at];
        const Vec a{c[0], c[1], c[2]}, e1 = Vec{c[3], c[4], c[5]} - a, e2 = Vec{c[6], c[7], c[8]} - a;
        const Vec p = cross(d, e2);
        const double det = dot(e1, p);
        if (det == 0) continue;
        const Vec s = o - a, q = cross(s, e1);
        const double u = dot(s, p) / det, v = dot(d, q) / det, t = dot(e2, q) / det;
        if (u < 0 || v < 0 || u + v > 1 || t <= 0) continue;
        const int way = det < 0 ? 1 : -1;
        result.distance += way * t;
        result.exits += way;
        result.crossings++;
    }
    return result;
}

struct Tree {
    std::vector<Node> nodes;
    std::vector<Triangle> triangles;
};
static Tree makeTree(std::vector<float>& shape) {
    const int count = int(shape.size() / 9);
    View<vec3> corners{reinterpret_cast<vec3*>(shape.data())};
    std::vector<vec3> centres(count);
    std::vector<int> order(count);
    std::vector<Job> jobs(128);
    std::vector<Pause> pause(1);
    Tree tree{std::vector<Node>(size_t(count) * 2), std::vector<Triangle>(count)};
    prepare(corners, {centres.data()}, {order.data()}, 0, count);
    Progress progress = begin({jobs.data()}, {pause.data()}, count);
    while (progress.waiting > 0)
        progress = buildSome(corners, {centres.data()}, {order.data()}, {tree.nodes.data()}, {jobs.data()}, {pause.data()},
                             progress.waiting, progress.nodeCount, 5000);
    pack(corners, {order.data()}, {tree.triangles.data()}, 0, count);
    return tree;
}
static Thickness measure(Tree& tree, const float* r) {
    return thickness({tree.nodes.data()}, {tree.triangles.data()}, {r[0], r[1], r[2]}, {r[3], r[4], r[5]});
}
static double sphereThickness(const float* r) {
    const Vec o{r[0], r[1], r[2]}, d{r[3], r[4], r[5]};
    const double b = dot(o, d);
    return -b + std::sqrt(b * b - dot(o, o) + RADIUS * RADIUS);
}

static bool compareShape(const char* name, std::vector<float>& shape, const std::vector<float>& rays, const float* luau) {
    Tree tree = makeTree(shape);
    std::vector<Thickness> mine(RAYS);
    const auto start = std::chrono::steady_clock::now();
    for (int i = 0; i < RAYS; i++) mine[i] = measure(tree, &rays[size_t(i) * 6]);
    const double time = std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - start).count() / RAYS;

    int both = 0, identical = 0, cppRefused = 0, luauRefused = 0, apart = 0;
    double worst = 0;
    for (int i = 0; i < RAYS; i++) {
        const bool cppGood = mine[i].exits == 1, luauGood = luau[i] >= 0;
        cppRefused += !cppGood;
        luauRefused += !luauGood;
        if (!cppGood || !luauGood) continue;
        both++;
        identical += mine[i].distance == luau[i];
        const double gap = std::fabs(double(mine[i].distance) - luau[i]);
        worst = std::fmax(worst, gap);
        apart += !(gap <= ABSOLUTE_TOLERANCE);
    }
    int cppWrong = 0, luauWrong = 0, reentered = 0;
    for (int i = 0; i < CHECKED; i++) {
        const Exact exact = everyTriangle(shape, &rays[size_t(i) * 6]);
        if (exact.exits != 1) continue; // clips an edge even in double precision
        reentered += exact.crossings > 1;
        if (mine[i].exits == 1) cppWrong += !(std::fabs(mine[i].distance - exact.distance) <= ABSOLUTE_TOLERANCE);
        if (luau[i] >= 0) luauWrong += !(std::fabs(luau[i] - exact.distance) <= ABSOLUTE_TOLERANCE);
    }
    // Refusing a ray is safe, but should be rare: one in 2,000 at most
    const bool pass = apart == 0 && cppWrong == 0 && luauWrong == 0 && cppRefused <= RAYS / 2000 && luauRefused <= RAYS / 2000;
    std::printf("%s  %s: %d triangles, %d rays\n", pass ? "PASS" : "FAIL", name, int(shape.size() / 9), RAYS);
    std::printf("  C++ against Luau: %d compared, %d identical, worst gap %.3g studs, %d too far apart\n", both, identical, worst, apart);
    std::printf("  refused for clipping an edge: C++ %d, Luau %d\n", cppRefused, luauRefused);
    std::printf("  against every triangle (%d rays, %d pass through more than one part): C++ wrong %d, Luau wrong %d\n", CHECKED, reentered, cppWrong, luauWrong);
    std::printf("  C++ %.2f us/ray\n", time);
    return pass;
}

// The ball is made of flat triangles, so it can't match a true sphere exactly.
// If the maths is right, halving the triangles' size quarters the error.
static bool compareSphere() {
    double average[3];
    const int sizes[3] = {16, 32, 64};
    std::printf("Against the exact sphere formula:\n");
    for (int k = 0; k < 3; k++) {
        std::vector<float> shape = makeShape(false, sizes[k]);
        const std::vector<float> rays = makeRays(shape);
        Tree tree = makeTree(shape);
        double sum = 0, thick = 0;
        int count = 0;
        for (int i = 0; i < RAYS; i++) {
            const Thickness t = measure(tree, &rays[size_t(i) * 6]);
            if (t.exits != 1) continue;
            const double exact = sphereThickness(&rays[size_t(i) * 6]);
            sum += std::fabs(t.distance - exact);
            thick += exact;
            count++;
        }
        average[k] = sum / count;
        std::printf("  %6d triangles: average error %.5f studs, average thickness %.3f\n", int(shape.size() / 9), average[k], thick / count);
    }
    const double first = average[0] / average[1], second = average[1] / average[2];
    const bool pass = average[2] < 0.005 && first > 3 && first < 5 && second > 3 && second < 5;
    std::printf("%s  error shrinks %.1f and %.1f times for each halving (4 expected)\n", pass ? "PASS" : "FAIL", first, second);
    return pass;
}

// With pieces missing, most rays that cross a gap must be refused. A ray that
// loses both a way in and a way out can't be told apart, which should be rare.
static bool checkHoles() {
    std::vector<float> whole = makeShape(true, 32), holed;
    const std::vector<float> rays = makeRays(whole);
    for (size_t t = 0; t < whole.size() / 9; t++)
        if (t % 50 != 0) holed.insert(holed.end(), whole.begin() + t * 9, whole.begin() + t * 9 + 9);
    Tree before = makeTree(whole), after = makeTree(holed);
    int refused = 0, wrong = 0;
    for (int i = 0; i < RAYS; i++) {
        const Thickness a = measure(before, &rays[size_t(i) * 6]), b = measure(after, &rays[size_t(i) * 6]);
        if (b.exits != 1) refused++;
        else wrong += !(std::fabs(a.distance - b.distance) <= ABSOLUTE_TOLERANCE);
    }
    const bool pass = refused > RAYS / 100 && wrong <= RAYS / 2000;
    std::printf("%s  jack with 1 in 50 triangles missing: %d rays refused, %d wrong answers let through\n", pass ? "PASS" : "FAIL", refused, wrong);
    return pass;
}

int main(int argc, char** argv) {
    if (argc != 2) return std::fprintf(stderr, "usage: compare_thickness <file, or - to check only the C++>\n"), 2;
    const bool sphere = compareSphere() & checkHoles();
    if (std::string(argv[1]) == "-") return sphere ? 0 : 1;
    std::ifstream file(argv[1], std::ios::binary);
    const std::string text((std::istreambuf_iterator<char>(file)), {});
    std::vector<float> ball = makeShape(false, 32), jack = makeShape(true, 32);
    const std::vector<float> ballRays = makeRays(ball), jackRays = makeRays(jack);
    const uint32_t mine = checksum(ball) ^ checksum(ballRays) ^ (checksum(jack) * 2) ^ (checksum(jackRays) * 4);
    const uint32_t theirs = uint32_t(std::strtoul(between(text, "<sum>", "</sum>").c_str(), nullptr, 10));
    const std::vector<uint8_t> raw = decode64(between(text, "<data>", "</data>"));
    if (raw.size() != size_t(RAYS) * 8) return std::printf("FAIL, got %zu result bytes, want %d\n", raw.size(), RAYS * 8), 1;
    if (mine != theirs) return std::printf("FAIL, inputs differ\n"), 1;
    std::vector<float> luau(size_t(RAYS) * 2);
    std::memcpy(luau.data(), raw.data(), raw.size());
    std::printf("Luau: %s\n", between(text, "<note>", "</note>").c_str());
    const bool first = compareShape("ball", ball, ballRays, luau.data());
    const bool second = compareShape("jack", jack, jackRays, luau.data() + RAYS);
    return sphere && first && second ? 0 : 1;
}
