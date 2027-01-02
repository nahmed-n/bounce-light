// The picture side of reflections: keeps what earlier frames traced as the camera
// moves, and turns it into pixels. The rays are Roblox's own, cast from Luau.
// Everything is measured in texels from the corner of the mirror: x along a row,
// y down the rows, and z out of the front.
#pragma once
#include "dialect.h"

constexpr float FAR_AWAY = 100000.0f;

struct Texel {
    vec3 light;  // what is reflected there, linear
    float depth; // how far past the mirror it seems to be
    float age;   // how many rays it is made of; 0 if it has none, -1 if it is out of view
};

// The same picture from a new place. What a mirror shows seems to lie behind it, so
// this finds where the thing now seen through each texel was seen before.
// view is the way the camera faces, and cone the cosine of how far to the side it sees.
KERNEL void reproject(View<Texel> before, View<Texel> after, int width, int height, int fromRow, int toRow,
                      vec3 eyeBefore, vec3 eye, vec3 view, float cone) {
    for (int y = fromRow; y < toRow; y++) {
        for (int x = 0; x < width; x++) {
            int here = y * width + x;
            vec3 spot = vec3{asFloat(x) + 0.5f, asFloat(y) + 0.5f, 0};
            vec3 away = spot - eye;
            float distance = squareRoot(dot(away, away));
            if (dot(away, view) < cone * distance) {
                after[here] = Texel{vec3{0, 0, 0}, FAR_AWAY, -1};
                continue;
            }
            vec3 direction = away * (1.0f / distance);
            float depth = before[here].depth;
            vec3 was = spot;
            bool known = true;
            for (int turn = 0; turn < 2; turn++) { // the first try is off where the depth changes
                vec3 behind = spot + direction * depth;
                was = eyeBefore + (behind - eyeBefore) * (eyeBefore.z / (eyeBefore.z - behind.z));
                int column = roundDown(was.x);
                int row = roundDown(was.y);
                known = column >= 0 && column < width && row >= 0 && row < height;
                if (known) depth = before[row * width + column].depth;
            }
            vec3 light = vec3{0, 0, 0};
            float total = 0;
            float age = 0;
            if (known) { // mix the four nearest, leaving out any that have nothing
                int left = roundDown(was.x - 0.5f);
                int top = roundDown(was.y - 0.5f);
                float across = was.x - 0.5f - asFloat(left);
                float down = was.y - 0.5f - asFloat(top);
                for (int j = 0; j < 2; j++) {
                    for (int i = 0; i < 2; i++) {
                        int column = left + i;
                        int row = top + j;
                        if (column >= 0 && column < width && row >= 0 && row < height) {
                            int from = row * width + column;
                            float share = (i == 0 ? 1.0f - across : across) * (j == 0 ? 1.0f - down : down);
                            if (before[from].age > 0 && share > 0.001f) {
                                light = light + before[from].light * share;
                                age = age + before[from].age * share;
                                total = total + share;
                            }
                        }
                    }
                }
            }
            if (total > 0.25f) {
                after[here] = Texel{light * (1.0f / total), depth, age / total};
            } else {
                after[here] = Texel{vec3{0, 0, 0}, depth, 0};
            }
        }
    }
}

// Linear light to what a screen expects, within 0.3%
HELPER float toScreen(float light) {
    float a = squareRoot(maxf(minf(light, 1.0f), 0.0f));
    float b = squareRoot(a);
    return maxf(minf(0.585122381f * a + 0.783140355f * b - 0.368262736f * squareRoot(b), 1.0f), 0.0f);
}

// Turns some rows into pixels: red, green, blue and alpha, a byte each. Smooths each
// texel with the four beside it, and reflects more at a glancing angle, as real surfaces
// do. base is how much is reflected looking straight down.
KERNEL void paint(View<Texel> texels, View<int> pixels, int width, int height, int fromRow, int toRow,
                  vec3 eye, float strength, float base) {
    for (int y = fromRow; y < toRow; y++) {
        for (int x = 0; x < width; x++) {
            int here = y * width + x;
            float age = texels[here].age;
            float total = age > 0 ? minf(age, 4.0f) * 2.0f : 0.0f;
            vec3 light = texels[here].light * total;
            if (x > 0) {
                float next = texels[here - 1].age;
                if (next > 0) {
                    light = light + texels[here - 1].light * minf(next, 4.0f);
                    total = total + minf(next, 4.0f);
                }
            }
            if (x + 1 < width) {
                float next = texels[here + 1].age;
                if (next > 0) {
                    light = light + texels[here + 1].light * minf(next, 4.0f);
                    total = total + minf(next, 4.0f);
                }
            }
            if (y > 0) {
                float next = texels[here - width].age;
                if (next > 0) {
                    light = light + texels[here - width].light * minf(next, 4.0f);
                    total = total + minf(next, 4.0f);
                }
            }
            if (y + 1 < height) {
                float next = texels[here + width].age;
                if (next > 0) {
                    light = light + texels[here + width].light * minf(next, 4.0f);
                    total = total + minf(next, 4.0f);
                }
            }
            if (total > 0) {
                light = light * (1.0f / total);
                vec3 away = vec3{asFloat(x) + 0.5f, asFloat(y) + 0.5f, 0} - eye;
                float glance = 1.0f - eye.z / squareRoot(dot(away, away));
                float squared = glance * glance;
                float shown = strength * (base + (1.0f - base) * squared * squared * glance);
                int alpha = roundDown(minf(shown, 1.0f) * 255.0f + 0.5f);
                int red = roundDown(toScreen(light.x) * 255.0f + 0.5f);
                int green = roundDown(toScreen(light.y) * 255.0f + 0.5f);
                int blue = roundDown(toScreen(light.z) * 255.0f + 0.5f);
                int top = alpha < 128 ? alpha : alpha - 256; // an int has no room for the last bit
                pixels[here] = top * 16777216 + blue * 65536 + green * 256 + red;
            } else {
                pixels[here] = 0;
            }
        }
    }
}
