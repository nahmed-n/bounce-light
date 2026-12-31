// The ray tracer: a tree of boxes over triangles, so a ray only tests the few
// triangles near its path. The caller owns every array.
#pragma once
#include "dialect.h"

constexpr float TINY = 1e-9f;
constexpr float THIRD = 1.0f / 3.0f;
constexpr int LEAF_SIZE = 4;

struct Node {
    vec3 low;
    vec3 high;
    int first; // first child, or first triangle in a leaf
    int count; // triangles in a leaf; 0 for a branch
};

struct Triangle {
    vec3 corner;
    vec3 edge1;
    vec3 edge2;
};

struct Hit {
    float distance; // in lengths of the direction
    int triangle;   // in tree order; -1 for a miss
};

struct Thickness {
    float distance; // solid the ray passes through, in lengths of the direction
    int exits;      // times it leaves the solid minus times it enters
};

struct Job { // part of the tree still to build
    int node;
    int first;
    int count;
};

struct Pause { // how far the next job has got, if it was too big for one step
    int scanned; // triangles measured so far; 0 for a job not yet started
    int left;    // the triangles still to be put on a side of the split
    int right;
    vec3 low;
    vec3 high;
    vec3 centreLow;
    vec3 centreHigh;
};

struct Progress {
    int waiting;   // jobs still to do
    int nodeCount; // nodes made so far
};

HELPER float inverse(float d) { return 1.0f / (absf(d) < TINY ? TINY : d); }

HELPER float along(vec3 v, int axis) { return axis == 0 ? v.x : (axis == 1 ? v.y : v.z); }

// Distance at which a ray enters a box, if that is within the limit
HELPER float enterBox(vec3 origin, vec3 inverseDir, vec3 low, vec3 high, float limit) {
    vec3 a = (low - origin) * inverseDir;
    vec3 b = (high - origin) * inverseDir;
    vec3 enter = min3(a, b);
    vec3 leave = max3(a, b);
    float nearest = maxf(maxf(enter.x, enter.y), maxf(enter.z, 0));
    float farthest = minf(minf(leave.x, leave.y), minf(leave.z, limit));
    return nearest <= farthest ? nearest : MISS;
}

// Building happens in steps, so a big map can be spread over many frames:
// prepare every triangle, begin, buildSome until nothing is waiting, then pack.
// corners holds three points per triangle; centres is working space, one per
// triangle; order ends up as tree order -> input triangle.
KERNEL void prepare(View<vec3> corners, View<vec3> centres, View<int> order, int from, int to) {
    for (int i = from; i < to; i++) {
        order[i] = i;
        centres[i] = (corners[i * 3] + corners[i * 3 + 1] + corners[i * 3 + 2]) * THIRD;
    }
}

KERNEL Progress begin(View<Job> jobs, View<Pause> pause, int triangleCount) {
    pause[0].scanned = 0;
    jobs[0] = Job{0, 0, triangleCount};
    return Progress{1, 1};
}

// Visits at most this many triangles, stopping partway through a job if it has
// to. Each job visits its triangles twice: to measure them, then to split them.
// nodes needs room for two per triangle, jobs for 128, and pause for one.
KERNEL Progress buildSome(View<vec3> corners, View<vec3> centres, View<int> order, View<Node> nodes, View<Job> jobs,
                          View<Pause> pause, int waiting, int nodeCount, int budget) {
    int scanned = pause[0].scanned;
    int left = pause[0].left;
    int right = pause[0].right;
    vec3 low = pause[0].low;
    vec3 high = pause[0].high;
    vec3 centreLow = pause[0].centreLow;
    vec3 centreHigh = pause[0].centreHigh;
    while (waiting > 0 && budget > 0) {
        waiting--;
        Job job = jobs[waiting];
        if (scanned == 0) {
            left = job.first;
            right = job.first + job.count - 1;
            low = vec3{MISS, MISS, MISS};
            high = vec3{-MISS, -MISS, -MISS};
            centreLow = low;
            centreHigh = high;
        }
        int from = job.first + scanned;
        int visits = job.count - scanned < budget ? job.count - scanned : budget;
        for (int i = from; i < from + visits; i++) {
            int triangle = order[i];
            vec3 a = corners[triangle * 3];
            vec3 b = corners[triangle * 3 + 1];
            vec3 c = corners[triangle * 3 + 2];
            vec3 centre = centres[triangle];
            low = min3(min3(low, a), min3(b, c));
            high = max3(max3(high, a), max3(b, c));
            centreLow = min3(centreLow, centre);
            centreHigh = max3(centreHigh, centre);
        }
        scanned += visits;
        budget -= visits;
        if (scanned < job.count) { // out of budget, so this job stays on top
            waiting++;
            break;
        }
        if (job.count <= LEAF_SIZE) {
            nodes[job.node] = Node{low, high, job.first, job.count};
            scanned = 0;
            continue;
        }

        // Split the longest side of the box around the triangle centres in half
        vec3 size = centreHigh - centreLow;
        int axis = 0;
        if (size.y > size.x) axis = 1;
        if (size.z > along(size, axis)) axis = 2;
        float middle = (along(centreLow, axis) + along(centreHigh, axis)) * 0.5f;
        int unsorted = right - left + 1;
        int moves = unsorted < budget ? unsorted : budget;
        for (int i = 0; i < moves; i++) { // each one settles one triangle
            int triangle = order[left];
            if (along(centres[triangle], axis) < middle) {
                left++;
            } else {
                order[left] = order[right];
                order[right] = triangle;
                right--;
            }
        }
        budget -= moves;
        if (moves < unsorted) {
            waiting++;
            break;
        }
        int leftCount = left - job.first;
        if (leftCount == 0 || leftCount == job.count) leftCount = divideDown(job.count, 2); // all in one spot

        nodes[job.node] = Node{low, high, nodeCount, 0};
        jobs[waiting] = Job{nodeCount + 1, job.first + leftCount, job.count - leftCount};
        jobs[waiting + 1] = Job{nodeCount, job.first, leftCount};
        waiting += 2;
        nodeCount += 2;
        scanned = 0;
    }
    pause[0] = Pause{scanned, left, right, low, high, centreLow, centreHigh};
    return Progress{waiting, nodeCount};
}

// Copies the triangles into tree order, ready for tracing
KERNEL void pack(View<vec3> corners, View<int> order, View<Triangle> triangles, int start, int end) {
    for (int i = start; i < end; i++) {
        int from = order[i] * 3;
        vec3 corner = corners[from];
        triangles[i] = Triangle{corner, corners[from + 1] - corner, corners[from + 2] - corner};
    }
}

// Follows one ray to the nearest triangle, either side. With anyHit it stops at
// the first thing in the way, which is all a shadow needs. The tree can't be empty.
KERNEL Hit trace(View<Node> nodes, View<Triangle> triangles, vec3 origin, vec3 direction, float maxDistance, bool anyHit) {
    vec3 inverseDir = {inverse(direction.x), inverse(direction.y), inverse(direction.z)};
    float best = maxDistance;
    int bestTriangle = -1;
    if (enterBox(origin, inverseDir, nodes[0].low, nodes[0].high, best) == MISS) return Hit{MISS, -1};

    int stack[128];
    int depth = 0;
    int current = 0;
    while (true) {
        int first = nodes[current].first;
        int count = nodes[current].count;
        bool goBack = true;
        if (count > 0) {
            // Leaf: Moller-Trumbore test against each triangle
            for (int i = first; i < first + count; i++) {
                Triangle triangle = triangles[i];
                vec3 p = cross(direction, triangle.edge2);
                float det = dot(triangle.edge1, p);
                if (absf(det) <= TINY) continue;
                float inverseDet = 1.0f / det;
                vec3 s = origin - triangle.corner;
                float u = dot(s, p) * inverseDet;
                if (u < 0 || u > 1) continue;
                vec3 q = cross(s, triangle.edge1);
                float v = dot(direction, q) * inverseDet;
                if (v < 0 || u + v > 1) continue;
                float distance = dot(triangle.edge2, q) * inverseDet;
                if (distance > 0 && distance < best) {
                    best = distance;
                    bestTriangle = i;
                    if (anyHit) return Hit{best, bestTriangle};
                }
            }
        } else {
            // Branch: go to the nearer child, keep the other for later
            int nearChild = first;
            int farChild = first + 1;
            float nearDistance = enterBox(origin, inverseDir, nodes[first].low, nodes[first].high, best);
            float farDistance = enterBox(origin, inverseDir, nodes[first + 1].low, nodes[first + 1].high, best);
            if (farDistance < nearDistance) {
                nearChild = first + 1;
                farChild = first;
                float swap = nearDistance;
                nearDistance = farDistance;
                farDistance = swap;
            }
            if (nearDistance < MISS) {
                current = nearChild;
                goBack = false;
                if (farDistance < MISS) {
                    stack[depth] = farChild;
                    depth++;
                }
            }
        }
        if (goBack) {
            if (depth == 0) break;
            depth--;
            current = stack[depth];
        }
    }
    if (bestTriangle < 0) return Hit{MISS, -1};
    return Hit{best, bestTriangle};
}

// How much solid a ray passes through, for light shining through things. Every
// way out adds its distance and every way in takes it away, so the order doesn't
// matter and gaps between limbs don't count.
// Starting inside a closed mesh, exits is 1. Anything else means the ray clipped
// an edge or left through a hole, so don't use the distance. A ray that loses a
// way in and a way out still gives 1, so check that meshes are closed beforehand.
KERNEL Thickness thickness(View<Node> nodes, View<Triangle> triangles, vec3 origin, vec3 direction) {
    vec3 inverseDir = {inverse(direction.x), inverse(direction.y), inverse(direction.z)};
    float total = 0;
    int exits = 0;
    int stack[128];
    int depth = 1;
    stack[0] = 0;
    while (depth > 0) {
        depth--;
        int current = stack[depth];
        if (enterBox(origin, inverseDir, nodes[current].low, nodes[current].high, MISS) == MISS) continue;
        int first = nodes[current].first;
        int count = nodes[current].count;
        if (count == 0) {
            stack[depth] = first;
            stack[depth + 1] = first + 1;
            depth += 2;
            continue;
        }
        for (int i = first; i < first + count; i++) {
            Triangle triangle = triangles[i];
            vec3 p = cross(direction, triangle.edge2);
            float det = dot(triangle.edge1, p);
            if (absf(det) <= TINY) continue;
            float inverseDet = 1.0f / det;
            vec3 s = origin - triangle.corner;
            float u = dot(s, p) * inverseDet;
            if (u < 0 || u > 1) continue;
            vec3 q = cross(s, triangle.edge1);
            float v = dot(direction, q) * inverseDet;
            if (v < 0 || u + v > 1) continue;
            float distance = dot(triangle.edge2, q) * inverseDet;
            if (distance <= 0) continue;
            if (det < 0) { // facing the same way as the ray, so this is a way out
                total += distance;
                exits++;
            } else {
                total -= distance;
                exits--;
            }
        }
    }
    return Thickness{total, exits};
}

// The direction a triangle faces, with length 1
KERNEL vec3 normal(View<Triangle> triangles, int triangle) {
    vec3 facing = cross(triangles[triangle].edge1, triangles[triangle].edge2);
    float length = squareRoot(dot(facing, facing));
    if (length < TINY) return vec3{0, 1, 0};
    return facing * (1.0f / length);
}
