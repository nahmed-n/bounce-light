"""Run with: python test_kernelc.py"""
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from kernelc import KernelError, compile_file

DIALECT = os.path.join(HERE, "..", "kernels", "dialect.h").replace("\\", "/")


def build(code):
    """Compiles a snippet. Its first line is line 2, after the include."""
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "snippet.h")
        with open(path, "w", encoding="utf8") as file:
            file.write(f'#include "{DIALECT}"\n{code}\n')
        return compile_file(path)


def result_of(expression, params="float a, float b, float c"):
    """The Luau written for one returned expression."""
    luau = build(f"KERNEL float f({params}) {{ return {expression}; }}")
    return luau.split("\treturn ")[1].split("\n")[0]


class Expressions(unittest.TestCase):
    def check(self, cpp, luau, **more):
        self.assertEqual(result_of(cpp, **more), luau)

    def test_order_of_maths_is_kept(self):
        self.check("a - (b - c)", "a - (b - c)")
        self.check("(a - b) - c", "a - b - c")
        self.check("a + (b + c)", "a + (b + c)")
        self.check("a / (b * c)", "a / (b * c)")
        self.check("a / b * c", "a / b * c")
        self.check("(a + b) * c", "(a + b) * c")

    def test_minus_signs(self):
        self.check("-(-a)", "-(-a)")
        self.check("a - -b", "a - -b")
        self.check("-(a + b)", "-(a + b)")
        self.check("a * -2", "a * -2")

    def test_logic(self):
        self.check("(a < b || b < c) && a != c ? a : b", "if (a < b or b < c) and a ~= c then a else b")
        self.check("!(a < b) ? a : b", "if not (a < b) then a else b")
        self.check("1 + (a < b ? a : b)", "1 + (if a < b then a else b)")

    def test_vectors(self):
        self.check("(v + v * a).x", "(v + v * a).x", params="float a, vec3 v")
        self.check("dot(v, vec3{a, 0, 1})", "vector.dot(v, vector.create(a, 0, 1))", params="float a, vec3 v")

    def test_changing_between_kinds(self):
        self.check("asFloat(i) * a", "i * a", params="float a, int i")
        self.check("a * asFloat(i + 1)", "a * (i + 1)", params="float a, int i")
        self.check("a - asFloat(roundDown(a))", "a - math.floor(a)")

    def test_numbers(self):
        self.check("0.1f", "0.1")
        self.check("1e-9f", "1e-9")
        self.check("16777216.0f", "16777216")
        self.check("a * 0.5f", "a * 0.5")

    def test_helpers(self):
        # Used twice, so it is worked out once first
        self.assertIn("local x: number = a + 1\n\treturn x * x\n", build(
            "HELPER float g(float x) { return x * x; }\nKERNEL float f(float a) { return g(a + 1); }"))
        # Not worked out early when it may not be needed at all
        self.assertIn("return if a > 0 then g(a + 1) else 0", build(
            "HELPER float g(float x) { return x * x; }\nKERNEL float f(float a) { return a > 0 ? g(a + 1) : 0; }"))
        # The helper's own local must not clash with the caller's
        self.assertIn("local b_2: number = a * 2\n\treturn b + b_2 * b_2", build(
            "HELPER float g(float x) { float b = x * 2; return b * b; }\n"
            "KERNEL float f(float a, float b) { return b + g(a); }"))
        self.assertNotIn("local function", build(
            "HELPER float g(float x) { return x * x; }\nKERNEL float f(float a) { return g(a); }"))
        # Swapping both names at once must not mix them up
        self.assertIn("return b - a", build(
            "HELPER float g(float a, float b) { return a - b; }\nKERNEL float f(float a, float b) { return g(b, a); }"))

    def test_luau_words_are_renamed(self):
        self.assertIn("local end_: number = a", build("KERNEL float f(float a) { float end = a; return end; }"))

    def test_else(self):
        luau = build("KERNEL float f(float a) { if (a > 0) { return a; } else { return -a; } }")
        self.assertIn("\tif a > 0 then\n\t\treturn a\n\telse\n\t\treturn -a\n\tend\n", luau)


class Statements(unittest.TestCase):
    def body(self, cpp, params="int n, View<int> v"):
        luau = build("struct Pair { float a; vec3 b; int c; };\n"
                     f"HELPER Pair make(float a) {{ return Pair{{a, vec3{{a, a, a}}, 7}}; }}\n"
                     f"KERNEL float f({params}) {{ {cpp} }}")
        return luau.split("function Snippet.f(")[1].split("\n", 1)[1].split("\nend\n")[0].replace("\t", "")

    def test_counting_loops(self):
        loop = "float t = 0; for ({}) {{ t += 1; }} return t;"
        self.assertIn("for i = 0, n - 1 do", self.body(loop.format("int i = 0; i < n; i++")))
        self.assertIn("for i = 1, n do", self.body(loop.format("int i = 1; i <= n; i++")))
        self.assertIn("for i = 0, 9, 3 do", self.body(loop.format("int i = 0; i < 10; i += 3")))
        self.assertIn("for i = n, 1, -1 do", self.body(loop.format("int i = n; i > 0; i--")))

    def test_loops_that_change_their_own_end(self):
        # Luau works out a for loop's end once, C++ every time round
        text = self.body("float t = 0; for (int i = 0; i < n; i++) { n--; t += 1; } return t;")
        self.assertIn("while i < n do\nn = n - 1\nt = t + 1\ni = i + 1\nend", text)
        text = self.body("float t = 0; for (int i = 0; i < v[0]; i++) { v[0] = 1; t += 1; } return t;")
        self.assertIn("while i < buffer.readi32(v, 0) do", text)

    def test_loop_names_do_not_leak(self):
        text = self.body("int i = 5; for (int i = 0; i < n; i++) { n--; } return i == 5 ? 1.0f : 0.0f;")
        self.assertIn("local i_2: number = 0", text)
        self.assertIn("return if i == 5 then 1 else 0", text)

    def test_a_dropped_attempt_leaves_nothing_behind(self):
        luau = build("KERNEL int f(int n) { for (int i = 0; i < n; i++) { int list[4]; list[0] = i; n = list[0]; } return n; }")
        self.assertEqual(luau.count("buffer.create"), 1)

    def test_buffers(self):
        self.assertIn("buffer.writei32(v, (n + 1) * 4, buffer.readi32(v, n * 4) + 2)",
                      self.body("v[n + 1] = v[n] + 2; return 0;"))
        self.assertIn("return buffer.readf32(p, n * 20 + 8)", self.body("return p[n].b.y;", "int n, View<Pair> p"))
        self.assertIn("buffer.writei32(p, 36, 3)", self.body("p[1].c = 3; return 0;", "View<Pair> p"))

    def test_structs(self):
        text = self.body("Pair p = make(2); return p.a;", "int n")
        self.assertIn("local p_a: number, p_b: vector, p_c: number = make(2)\nreturn p_a", text)
        self.assertEqual(self.body("Pair p = v[n]; return p.a;", "int n, View<Pair> v"),
                         "local at: number = n * 20\nlocal p_a: number = buffer.readf32(v, at)\nreturn p_a")

    def test_swapping_reads_before_writing(self):
        text = self.body("v[0] = Pair{v[1].a, v[1].b, v[0].c}; return 0;", "View<Pair> v")
        self.assertLess(text.rindex("read"), text.index("write"))

    def test_local_arrays(self):
        luau = build("KERNEL int f(int n) { int list[8]; list[n] = 4; return list[n]; }")
        self.assertIn("local f_list: buffer = buffer.create(32)", luau)
        self.assertIn("buffer.writei32(f_list, n * 4, 4)", luau)


class Rejections(unittest.TestCase):
    def rejects(self, code, message, line=2):
        with self.assertRaises(KernelError) as caught:
            build(code)
        self.assertIn(message, str(caught.exception))
        self.assertIn(f"snippet.h:{line}:", str(caught.exception))

    def test_outside_the_dialect(self):
        self.rejects("KERNEL float f(float a) {\n for (;;) { }\n return a; }", "needs all three parts", 3)
        self.rejects("KERNEL float f(float a) {\n float* p = new float; return a; }", "has type 'float *'", 3)
        self.rejects("KERNEL float f(float a) { return a + (a = 2); }", "on a line of their own")
        self.rejects("KERNEL float f(long long a) { return 1; }", "has type 'long long'")
        self.rejects("KERNEL int f(int a) { return a / 2; }", "divideDown")
        self.rejects("KERNEL float f(int a) { return a; }", "mixes in int or double")
        self.rejects("KERNEL float f(vec3 a) { a.x = 1; return a.x; }", "make a new vec3")
        self.rejects("KERNEL float f(float a) { do { a = 1; } while (a < 0); return a; }", "use while")
        self.rejects("KERNEL float f(View<bool> a) { return 1; }", "can't be kept in an array")
        self.rejects("KERNEL double f(float a) { return a; }", "returns 'double'")
        self.rejects("KERNEL float f(float a) { return a * 0.5; }", "use float")
        self.rejects("KERNEL float f(float a) { float b; return a; }", "needs a starting value")
        self.rejects("KERNEL float f(float a) { static float b = 1; return a; }", "only plain local variables")
        self.rejects("KERNEL float f(float a) { return a; a; }", "can never run")

    def test_file_level(self):
        self.rejects("float state = 1;\nKERNEL float f() { return state; }", "must be constexpr")
        self.rejects("float f(float a) { return a; }", "must be marked KERNEL or HELPER")
        self.rejects("struct S { double a; };\nKERNEL float f() { return 1; }", "struct fields must be")
        self.rejects("class S { float a; };\nKERNEL float f() { return 1; }", "only constexpr values")
        self.rejects("KERNEL float f(float a) { return a; }\nKERNEL float f(vec3 a) { return a.x; }", "two functions", 3)
        self.rejects("KERNEL float f(float a) { return a > 0 ? f(a - 1) : a; }", "functions can't call themselves")

    def test_hidden_names(self):
        self.rejects("constexpr float T = 1;\nKERNEL float f(float T) { return T; }", "already used", 3)

    def test_clang_errors_are_shown(self):
        self.rejects("KERNEL float f(float a) { return b; }", "undeclared identifier 'b'")
        self.rejects("KERNEL float f(float a) { if (a > 0) return a; }", "does not return a value")


if __name__ == "__main__":
    unittest.main()
