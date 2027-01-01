// The kernel dialect: everything a kernel may use besides plain C++ syntax.
// compiler/kernelc.py knows each name here and writes the Luau equivalent, so
// add new ones in both places. The bodies are only for the PC build.
#pragma once

#define KERNEL inline        // becomes a function in the Luau module
#define HELPER static inline // private; inlined where possible

struct vec3 {
    float x, y, z;
};

// An array owned by the caller; a Luau buffer on the other side. T is int,
// float, vec3 or a struct made of those. Nothing checks the index in C++.
template <class T> struct View {
    T* data;
    T& operator[](int i) const
#ifdef KERNELC
        ;
#else
    {
        return data[i];
    }
#endif
};

#ifdef KERNELC // read by the compiler: declarations are enough

extern const float MISS;
float absf(float a);
float minf(float a, float b);
float maxf(float a, float b);
float squareRoot(float a);
int roundDown(float a); // the whole number at or below a
float asFloat(int a);
int divideDown(int a, int b);
float dot(vec3 a, vec3 b);
vec3 cross(vec3 a, vec3 b);
vec3 min3(vec3 a, vec3 b);
vec3 max3(vec3 a, vec3 b);
vec3 operator+(vec3 a, vec3 b);
vec3 operator-(vec3 a, vec3 b);
vec3 operator*(vec3 a, vec3 b);
vec3 operator*(vec3 a, float s);

#else

#include <cmath>
#include <limits>

constexpr float MISS = std::numeric_limits<float>::infinity();
inline float absf(float a) { return std::fabs(a); }
inline float minf(float a, float b) { return a < b ? a : b; }
inline float maxf(float a, float b) { return a > b ? a : b; }
inline float squareRoot(float a) { return std::sqrt(a); }
inline int roundDown(float a) { return static_cast<int>(std::floor(a)); }
inline float asFloat(int a) { return static_cast<float>(a); }
// Whole-number division that rounds down, which is what Luau's // does
inline int divideDown(int a, int b) { return a / b - (a % b != 0 && (a < 0) != (b < 0)); }
inline float dot(vec3 a, vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline vec3 cross(vec3 a, vec3 b) {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}
inline vec3 min3(vec3 a, vec3 b) { return {minf(a.x, b.x), minf(a.y, b.y), minf(a.z, b.z)}; }
inline vec3 max3(vec3 a, vec3 b) { return {maxf(a.x, b.x), maxf(a.y, b.y), maxf(a.z, b.z)}; }
inline vec3 operator+(vec3 a, vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
inline vec3 operator-(vec3 a, vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
inline vec3 operator*(vec3 a, vec3 b) { return {a.x * b.x, a.y * b.y, a.z * b.z}; }
inline vec3 operator*(vec3 a, float s) { return {a.x * s, a.y * s, a.z * s}; }

#endif
