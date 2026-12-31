// Pieces both comparison programs use
#pragma once
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

constexpr double ABSOLUTE_TOLERANCE = 0.001;
constexpr double RELATIVE_TOLERANCE = 0.0001;

// The same generator as the Luau tests, so both sides make the same numbers
inline uint32_t state;
inline double unit() {
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    return (state >> 8) / 16777216.0;
}
inline double range(double low, double high) { return low + (high - low) * unit(); }

inline uint32_t checksum(const std::vector<float>& values) {
    uint32_t hash = 0;
    for (float value : values) {
        uint32_t bits;
        std::memcpy(&bits, &value, 4);
        hash = ((hash << 5) | (hash >> 27)) ^ bits;
    }
    return hash;
}

inline std::vector<uint8_t> decode64(const std::string& text) {
    std::vector<uint8_t> out;
    uint32_t bits = 0;
    int have = 0;
    for (char c : text) {
        int v = c >= 'A' && c <= 'Z' ? c - 'A' : c >= 'a' && c <= 'z' ? c - 'a' + 26 : c >= '0' && c <= '9' ? c - '0' + 52 : c == '+' ? 62 : c == '/' ? 63 : -1;
        if (v < 0) continue;
        bits = (bits << 6) | uint32_t(v);
        have += 6;
        if (have >= 8) {
            have -= 8;
            out.push_back(uint8_t(bits >> have));
        }
    }
    return out;
}

inline std::string between(const std::string& text, const std::string& open, const std::string& close) {
    size_t from = text.find(open);
    if (from == std::string::npos) return "";
    from += open.size();
    return text.substr(from, text.find(close, from) - from);
}

inline bool close(double a, double b) {
    if (std::isinf(a) || std::isinf(b)) return std::isinf(a) && std::isinf(b);
    return std::fabs(a - b) <= std::fmax(ABSOLUTE_TOLERANCE, RELATIVE_TOLERANCE * std::fabs(a));
}
