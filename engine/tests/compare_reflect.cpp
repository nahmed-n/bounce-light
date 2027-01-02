// Writes cases for studio-tests/ReflectTest.luau: pictures, cameras and what the
// C++ kernels make of them.  compare_reflect.exe <file>
// Also checks the idea behind reproject: moving the camera over a mirror that shows
// flat walls must give nearly the picture traced from the new place. Exits with 1 if not.
#include "../kernels/reflect.h"
#include <cstdio>
#include <random>
#include <vector>

static std::mt19937 rng(7);
static float roll(float low, float high) { return std::uniform_real_distribution<float>(low, high)(rng); }

static vec3 unit(vec3 v) { return v * (1.0f / squareRoot(dot(v, v))); }

// A room under the mirror: a striped floor and two walls. Returns light and depth.
static Texel see(vec3 eye, int x, int y, int width, int height) {
    vec3 spot{x + 0.5f, y + 0.5f, 0}, d = unit(spot - eye);
    float down = -60.0f / d.z;
    float side = d.x > 0 ? (width + 20.0f - spot.x) / d.x : (-20.0f - spot.x) / d.x;
    float t = minf(down, side);
    vec3 at = spot + d * t;
    bool stripe = (static_cast<int>(std::floor((t == down ? at.x : at.z) / 16)) & 1) != 0;
    return Texel{stripe ? vec3{0.8f, 0.3f, 0.1f} : vec3{0.1f, 0.3f, 0.6f}, t, 8};
}

int main(int count, char** words) {
    FILE* file = count > 1 ? fopen(words[1], "wb") : nullptr;
    const int cases = 8;
    if (file) fwrite(&cases, 4, 1, file);
    for (int n = 0; n < cases; n++) {
        int width = 20 + n * 5, height = 36 - n * 2;
        std::vector<Texel> before(width * height), after(width * height);
        std::vector<int> pixels(width * height);
        for (Texel& t : before) {
            float kind = roll(0, 1);
            t = Texel{{roll(0, 1.3f), roll(0, 1), roll(0, 1)}, kind < 0.1f ? FAR_AWAY : roll(0.5f, 200), kind < 0.2f ? 0 : kind < 0.3f ? -1 : roll(0.5f, 12)};
        }
        vec3 old{roll(-20, width + 20.0f), roll(-20, height + 20.0f), roll(3, 40)};
        vec3 eye = old + vec3{roll(-3, 3), roll(-3, 3), roll(-1, 1)};
        vec3 view = unit(vec3{width * 0.5f, height * 0.5f, 0} - eye);
        float cone = n % 2 ? 0.8f : -1.0f, strength = roll(0.3f, 1.2f), base = roll(0.05f, 0.6f);
        reproject({before.data()}, {after.data()}, width, height, 0, height, old, eye, view, cone);
        paint({after.data()}, {pixels.data()}, width, height, 0, height, eye, strength, base);
        if (file) {
            int sizes[2] = {width, height};
            float numbers[12] = {old.x, old.y, old.z, eye.x, eye.y, eye.z, view.x, view.y, view.z, cone, strength, base};
            fwrite(sizes, 4, 2, file);
            fwrite(numbers, 4, 12, file);
            fwrite(before.data(), sizeof(Texel), before.size(), file);
            fwrite(after.data(), sizeof(Texel), after.size(), file);
            fwrite(pixels.data(), 4, pixels.size(), file);
        }
    }
    if (file) fclose(file);

    // Moving past the mirror, with no new rays after the first picture
    const int width = 96, height = 96;
    bool fine = true;
    for (int steps : {1, 20}) for (float distance : {2.0f, 6.0f, 20.0f}) {
        float pace = distance / steps;
        vec3 eye{30, -25, 18};
        std::vector<Texel> now(width * height), next(width * height);
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++) now[y * width + x] = see(eye, x, y, width, height);
        std::vector<Texel> first = now;
        for (int i = 0; i < steps; i++) {
            vec3 moved = eye + vec3{pace, pace * 0.3f, 0};
            reproject({now.data()}, {next.data()}, width, height, 0, height, eye, moved, {0, 0, -1}, -1);
            std::swap(now, next);
            eye = moved;
        }
        double kept = 0, still = 0;
        int known = 0;
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++) {
                int i = y * width + x;
                if (now[i].age <= 0) continue;
                vec3 want = see(eye, x, y, width, height).light;
                known++;
                kept += absf(now[i].light.x - want.x);
                still += absf(first[i].light.x - want.x);
            }
        printf("moved %4.0f texels in %2d steps: error %.3f, without following the camera %.3f, %.0f%% kept\n", distance, steps, kept / known,
               still / known, 100.0 * known / (width * height));
        // The worst of these is 0.71, so a real change in the maths shows
        fine = fine && known > width * height / 2 && kept <= still * 0.75;
    }
    printf(fine ? "PASS\n" : "FAIL\n");
    return fine ? 0 : 1;
}
