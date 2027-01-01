"""Kernel compiler: restricted C++ in, strict native-ready Luau out.

    python kernelc.py ../kernels/intersect.h -o ../generated/Intersect.luau

Clang parses the C++ and hands over its syntax tree as JSON. This file checks
that the tree stays inside the dialect (kernels/dialect.h), turns it into a small
tree of its own, tidies that up, and prints Luau. Maths is never reordered: Luau
works in 64 bits, and the order decides how errors build up.

Structs never exist at run time. A struct variable becomes one local per field,
a View becomes a buffer, and a struct result becomes several results.
"""
import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
from dataclasses import dataclass, field

LUAU_TYPES = {"float": "number", "int": "number", "vec3": "vector", "bool": "boolean"}

# dialect.h name -> Luau
CALLS = {
    "absf": "math.abs", "minf": "math.min", "maxf": "math.max", "squareRoot": "math.sqrt",
    "roundDown": "math.floor",
    "dot": "vector.dot", "cross": "vector.cross", "min3": "vector.min", "max3": "vector.max",
}
FLATTEN = {"math.min", "math.max", "vector.min", "vector.max"}  # f(f(a, b), c) -> f(a, b, c)
CONSTANTS = {"MISS": "math.huge"}
VECTOR_OPERATORS = {"operator+": "+", "operator-": "-", "operator*": "*"}
BINARY = {"+": "+", "-": "-", "*": "*", "/": "/", "<": "<", ">": ">", "<=": "<=", ">=": ">=",
          "==": "==", "!=": "~=", "&&": "and", "||": "or"}
PRECEDENCE = {"or": 1, "and": 2, "<": 3, ">": 3, "<=": 3, ">=": 3, "==": 3, "~=": 3,
              "+": 5, "-": 5, "*": 6, "/": 6, "//": 6}
UNARY_PRECEDENCE, ATOM = 7, 9
LUAU_WORDS = {"and", "elseif", "end", "function", "in", "local", "nil", "not", "or", "repeat", "then", "until",
              "math", "vector", "buffer", "bit32", "table", "type", "export"}

# What to tell people about the C++ they can't use
REJECTED = {
    "CXXNewExpr": "'new' isn't allowed; kernels can't allocate memory",
    "CXXDeleteExpr": "'delete' isn't allowed; kernels can't allocate memory",
    "DoStmt": "'do' loops aren't supported; use while",
    "CXXForRangeStmt": "loops over a container aren't supported; count with an int",
    "SwitchStmt": "'switch' isn't supported; use if",
    "GotoStmt": "'goto' isn't allowed",
    "CXXThrowExpr": "exceptions aren't allowed",
    "CXXTryStmt": "exceptions aren't allowed",
    "LambdaExpr": "lambdas aren't allowed; write a HELPER",
    "CXXMemberCallExpr": "methods aren't allowed; write a HELPER",
    "CXXThisExpr": "classes aren't allowed",
    "StringLiteral": "text isn't allowed",
}
WRAPPERS = ("ParenExpr", "ExprWithCleanups", "MaterializeTemporaryExpr", "ConstantExpr")


class KernelError(Exception):
    pass


# ---------- our own tree: expressions ----------
@dataclass
class Number:
    value: float

@dataclass
class Boolean:
    value: bool

@dataclass
class Name:
    text: str

@dataclass
class Member:
    base: object
    part: str

@dataclass
class Unary:
    op: str
    value: object

@dataclass
class Binary:
    op: str
    left: object
    right: object

@dataclass
class Select:
    test: object
    yes: object
    no: object

@dataclass
class Call:
    target: str
    args: list
    kernel: bool = False  # True for one of our functions rather than a Luau one

@dataclass
class Load:
    view: object
    address: object  # in bytes
    type: str        # float or int

# ---------- statements ----------
@dataclass
class Let:
    names: list
    types: list
    value: object

@dataclass
class Assign:
    names: list
    values: list

@dataclass
class Store:
    view: object
    address: object
    type: str
    value: object

@dataclass
class Do:  # a call made for what it writes
    call: object

@dataclass
class Return:
    values: list

@dataclass
class If:
    test: object
    yes: list
    no: list

@dataclass
class While:
    test: object
    body: list

@dataclass
class Count:  # a numeric for
    name: str
    first: object
    last: object
    step: int
    body: list

@dataclass
class Jump:  # break or continue
    word: str

@dataclass
class Function:
    name: str
    params: list   # (name, Luau type)
    results: list  # Luau types
    exported: bool
    line: int
    notes: list
    body: list = field(default_factory=list)
    scratch: list = field(default_factory=list)  # (name, bytes): local arrays

@dataclass
class Module:
    source: str
    notes: list
    constants: list  # (name, Luau type, value)
    functions: list

@dataclass
class Place:
    """Somewhere in a buffer."""
    view: object
    index: object
    size: int    # bytes per element
    offset: int  # bytes into the element
    type: str


# ---------- walking our tree ----------
def rebuild(value, change):
    """Copies an expression bottom-up, passing every node through change()."""
    go = lambda each: rebuild(each, change)
    if isinstance(value, Member):
        value = Member(go(value.base), value.part)
    elif isinstance(value, Unary):
        value = Unary(value.op, go(value.value))
    elif isinstance(value, Binary):
        value = Binary(value.op, go(value.left), go(value.right))
    elif isinstance(value, Select):
        value = Select(go(value.test), go(value.yes), go(value.no))
    elif isinstance(value, Call):
        value = Call(value.target, [go(each) for each in value.args], value.kernel)
    elif isinstance(value, Load):
        value = Load(go(value.view), go(value.address), value.type)
    return change(value)


def rebuild_block(block, change):
    go = lambda value: rebuild(value, change)
    out = []
    for each in block:
        if isinstance(each, Let):
            each = Let(each.names, each.types, go(each.value))
        elif isinstance(each, Assign):
            each = Assign(each.names, [go(value) for value in each.values])
        elif isinstance(each, Store):
            each = Store(go(each.view), go(each.address), each.type, go(each.value))
        elif isinstance(each, Do):
            each = Do(go(each.call))
        elif isinstance(each, Return):
            each = Return([go(value) for value in each.values])
        elif isinstance(each, If):
            each = If(go(each.test), rebuild_block(each.yes, change), rebuild_block(each.no, change))
        elif isinstance(each, While):
            each = While(go(each.test), rebuild_block(each.body, change))
        elif isinstance(each, Count):
            each = Count(each.name, go(each.first), go(each.last), each.step, rebuild_block(each.body, change))
        out.append(each)
    return out


def inner_blocks(statement):
    if isinstance(statement, If):
        return [statement.yes, statement.no]
    return [statement.body] if isinstance(statement, (While, Count)) else []


def assigned_names(block):
    names = set()
    for each in block:
        if isinstance(each, Assign):
            names |= set(each.names)
        for part in inner_blocks(each):
            names |= assigned_names(part)
    return names


def has_continue(block):
    """Whether a continue in here belongs to the loop around this block."""
    return any(each == Jump("continue") or isinstance(each, If) and (has_continue(each.yes) or has_continue(each.no))
               for each in block)


def find(value, test):
    found = []

    def look(each):
        if test(each):
            found.append(each)
        return each
    rebuild(value, look)
    return found


def names_in(value):
    return {each.text for each in find(value, lambda each: isinstance(each, Name))}


def is_cheap(value):
    """Safe to write out more than once."""
    return isinstance(value, (Number, Boolean, Name)) or isinstance(value, Member) and is_cheap(value.base)


# ---------- reading Clang's tree ----------
def find_clang():
    for path in (os.environ.get("KERNELC_CLANG"), shutil.which("clang++"), r"C:\Program Files\LLVM\bin\clang++.exe"):
        if path and os.path.exists(path):
            return path
    raise KernelError("Clang wasn't found. Install LLVM, or set KERNELC_CLANG to clang++'s path.")


def parse(path):
    done = subprocess.run(
        [find_clang(), "-std=c++17", "-x", "c++", "-DKERNELC", "-fsyntax-only", "-Werror=return-type",
         "-Wno-pragma-once-outside-header", "-Wno-undefined-inline", "-Wno-unused-function",
         "-Xclang", "-ast-dump=json", path],
        capture_output=True, encoding="utf8")
    if done.returncode:
        raise KernelError(done.stderr.strip())
    tree = json.loads(done.stdout)
    fill_locations(tree)
    return tree


def fill_locations(tree):
    """Clang leaves out a file or line that matches the one before; put them back."""
    last = {"file": "", "line": 0}

    def visit(item):
        if isinstance(item, list):
            for each in item:
                visit(each)
        elif isinstance(item, dict):
            if "offset" in item and "tokLen" in item:
                last["file"] = item.get("file", last["file"])
                last["line"] = item.get("line", last["line"])
                item["file"], item["line"] = last["file"], last["line"]
            for each in list(item.values()):
                visit(each)
    visit(tree)


def written_at(node):
    """Where a node was written: (file, line, column)."""
    for spot in (node.get("loc") or {}, (node.get("range") or {}).get("begin") or {}):
        spot = spot.get("expansionLoc", spot)
        if "line" in spot:
            return spot["file"], spot["line"], spot.get("col", 0)
    return "", 0, 0


def bare(node):
    """Skips the wrappers Clang adds that don't change a value."""
    while True:
        inner = node.get("inner", [])
        if node["kind"] in WRAPPERS or node["kind"] == "ImplicitCastExpr" and node["castKind"] in (
                "LValueToRValue", "NoOp", "ArrayToPointerDecay") or node["kind"] == "CXXConstructExpr" and len(inner) == 1:
            node = inner[0]
        else:
            return node


class Reader:
    def __init__(self, path):
        self.path = path
        with open(path, encoding="utf8") as file:
            self.lines = file.read().splitlines()
        self.structs = {}    # name -> [(field, type, offset)]
        self.functions = {}  # C++ name -> Function
        self.returns = {}    # C++ name -> C++ result type
        self.shared = set()  # names of constants, which locals may not hide
        # Clang id -> Name, {field: Name} for a struct, or (Name, element type) for an array
        self.values = {}
        self.start_function()

    def start_function(self):
        self.used = set(self.shared)  # every Luau name seen in this function
        self.generated = set()        # the ones we made up
        self.pending = []             # statements the current expression needs first
        self.conditional = 0          # inside something that may not be evaluated
        self.scratch = []
        self.name = ""

    def fail(self, node, message):
        _, line, column = written_at(node)
        raise KernelError(f"{self.path}:{line}:{column}: error: {message}")

    # types
    def type_name(self, node):
        type_ = node.get("type", {})
        name = type_.get("desugaredQualType", type_.get("qualType", ""))
        return re.sub(r"\b(const|struct) ", "", name).strip()

    def simple_type(self, node, what=None):
        name = self.type_name(node)
        if name in LUAU_TYPES:
            return name
        hint = "; use float (add 'f' to numbers like 0.5f)" if name == "double" else ""
        hint = "; a struct can only be stored, returned or read field by field" if name in self.structs else hint
        self.fail(node, f"{what or 'this'} has type '{name}', but kernels only use float, int, bool and vec3{hint}")

    def size_of(self, node, type_):
        if type_ in ("float", "int"):
            return 4
        if type_ == "vec3":
            return 12
        if type_ in self.structs:
            return sum(self.size_of(node, kind) for _, kind, _ in self.structs[type_])
        self.fail(node, f"'{type_}' can't be kept in an array; use int, float, vec3 or a struct of those")

    # names
    def fresh(self, name):
        """A name that nothing else in this function uses."""
        base = name + "_" if name in LUAU_WORDS else name
        name, number = base, 1
        while name in self.used:
            number += 1
            name = f"{base}_{number}"
        self.used.add(name)
        self.generated.add(name)
        return name

    def declare(self, node, alone=False):
        """The Luau name for a C++ variable. alone means it may not hide another."""
        name = node["name"]
        if name in self.shared or name in self.functions:
            self.fail(node, f"'{name}' is already used in this file; pick another name")
        if name in LUAU_WORDS or name in self.generated or alone and name in self.used:
            return self.fresh(name)
        self.used.add(name)
        return name

    def hold(self, name, type_, value):
        """Works a value out first and gives back its name."""
        made = self.fresh(name)
        self.pending.append(Let([made], [type_], value))
        return Name(made)

    def notes_above(self, line):
        """The // comment block directly above a line."""
        notes = []
        at = line - 2
        while at >= 0 and self.lines[at].strip().startswith("//"):
            notes.insert(0, self.lines[at].strip()[2:].strip())
            at -= 1
        return notes

    # ---------- the file ----------
    def read(self):
        module = Module(self.path, [], [], [])
        for text in self.lines:
            if not text.startswith("//"):
                break
            module.notes.append(text[2:].strip())
        mine = os.path.normcase(os.path.abspath(self.path))
        for node in parse(self.path).get("inner", []):
            if node.get("isImplicit") or os.path.normcase(os.path.abspath(written_at(node)[0] or ".")) != mine:
                continue
            if node["kind"] == "VarDecl":
                module.constants.append(self.constant(node))
            elif node["kind"] == "FunctionDecl":
                module.functions.append(self.function(node))
            elif node["kind"] == "CXXRecordDecl" and node.get("tagUsed") == "struct":
                self.record(node)
            elif node["kind"] != "EmptyDecl":
                self.fail(node, "only constexpr values, structs, KERNEL functions and HELPER functions can go here")
        if not any(f.exported for f in module.functions):
            raise KernelError(f"{self.path}: error: there are no KERNEL functions in this file")
        return module

    def record(self, node):
        fields, offset = [], 0
        for each in node.get("inner", []):
            if each.get("isImplicit"):
                continue
            if each["kind"] != "FieldDecl":
                self.fail(each, "structs can only hold plain values")
            type_ = self.type_name(each)
            if type_ not in ("float", "int", "vec3"):
                self.fail(each, f"'{each['name']}' has type '{type_}'; struct fields must be float, int or vec3")
            fields.append((each["name"], type_, offset))
            offset += self.size_of(each, type_)
        self.structs[node["name"]] = fields

    def constant(self, node):
        if not node.get("constexpr"):
            self.fail(node, f"'{node['name']}' must be constexpr; kernels can't keep state between calls")
        type_ = LUAU_TYPES[self.simple_type(node, f"'{node['name']}'")]
        value = self.expression(node["inner"][0])
        name = self.declare(node)
        self.values[node["id"]] = Name(name)
        self.shared.add(name)
        return name, type_, value

    def function(self, node):
        self.start_function()
        name = node["name"]
        if not node.get("inline"):
            self.fail(node, f"'{name}' must be marked KERNEL or HELPER")
        if name in self.functions:
            self.fail(node, f"there are two functions called '{name}'; Luau needs different names")
        result = node["type"]["qualType"].split("(")[0].strip()
        if result == "void":
            results = []
        elif result in self.structs:
            results = [LUAU_TYPES[type_] for _, type_, _ in self.structs[result]]
        elif result in LUAU_TYPES:
            results = [LUAU_TYPES[result]]
        else:
            self.fail(node, f"'{name}' returns '{result}', but kernels only use float, int, bool, vec3 and structs")
        inner = node.get("inner", [])
        params = [self.parameter(each) for each in inner if each["kind"] == "ParmVarDecl"]
        body = next((each for each in inner if each["kind"] == "CompoundStmt"), None)
        if body is None:
            self.fail(node, f"'{name}' has no body")
        self.name, self.result = name, result
        line = written_at(node)[1]
        made = Function(name + "_" if name in LUAU_WORDS else name, params, results,
                        node.get("storageClass") != "static", line, self.notes_above(line))
        made.body = self.block(body)  # not registered yet, so calling itself is an error
        made.scratch = self.scratch
        self.functions[name] = made
        self.returns[name] = result
        return made

    def parameter(self, node):
        if "name" not in node:
            self.fail(node, "every parameter needs a name")
        view = re.fullmatch(r"View<(\w+)>", self.type_name(node))
        if view:
            self.size_of(node, view[1])
            name = self.declare(node)
            self.values[node["id"]] = (Name(name), view[1])
            return name, "buffer"
        type_ = LUAU_TYPES[self.simple_type(node, f"'{node['name']}'")]
        name = self.declare(node)
        self.values[node["id"]] = Name(name)
        return name, type_

    # ---------- statements ----------
    def block(self, node):
        inner = node.get("inner", []) if node["kind"] == "CompoundStmt" else [node]
        out = []
        for i, each in enumerate(inner):
            out += self.statement(each)
            if out and isinstance(out[-1], (Return, Jump)) and i + 1 < len(inner):
                self.fail(inner[i + 1], "this can never run; the line before it always leaves")
        return out

    def statement(self, node):
        outer, self.pending = self.pending, []
        made = self.statement_itself(node)
        made, self.pending = self.pending + made, outer
        return made

    def statement_itself(self, node):
        kind, inner = node["kind"], node.get("inner", [])
        if kind == "DeclStmt":
            for each in inner:
                self.pending += self.local(each)
            return []
        if kind == "ReturnStmt":
            if not inner:
                return [Return([])]
            if self.result in self.structs:
                return [Return(self.struct_value(inner[0]))]
            return [Return([self.expression(inner[0])])]
        if kind == "IfStmt":
            if node.get("hasInit") or node.get("hasVar"):
                self.fail(node, "declare variables before the if, not inside it")
            test = self.expression(inner[0])
            return [If(test, self.block(inner[1]), self.block(inner[2]) if len(inner) > 2 else [])]
        if kind == "WhileStmt":
            if node.get("hasVar"):
                self.fail(node, "declare variables before the while, not inside it")
            return [self.loop(inner[0], self.block(inner[1]))]
        if kind == "ForStmt":
            return self.for_loop(node)
        if kind in ("BreakStmt", "ContinueStmt"):
            return [Jump(kind[:-4].lower())]
        if kind == "NullStmt":
            return []
        if kind == "CompoundStmt":
            self.fail(node, "a loose { } block isn't supported")
        plain = bare(node)
        kind, inner = plain["kind"], plain.get("inner", [])
        if kind == "BinaryOperator" and plain["opcode"] == "=":
            return self.assign(inner[0], inner[1])
        if kind == "CXXOperatorCallExpr" and self.callee(inner[0]) == "operator=":
            return self.assign(inner[1], inner[2])
        if kind == "CompoundAssignOperator":
            return self.assign(inner[0], inner[1], self.operator(plain, plain["opcode"][:-1]))
        if kind == "UnaryOperator" and plain["opcode"] in ("++", "--"):
            return self.assign(inner[0], None, plain["opcode"][0])
        if kind == "CallExpr":
            call = self.call(plain)
            if not call.kernel:
                self.fail(node, "this result is never used")
            return [Do(call)]
        self.fail(node, REJECTED.get(kind, f"this kind of statement isn't supported ({kind})"))

    def local(self, node, alone=False):
        """Declares one local; anything it needs first is already pending."""
        if node["kind"] != "VarDecl" or node.get("storageClass"):
            self.fail(node, "only plain local variables can be declared here")
        name, type_ = node["name"], self.type_name(node)
        array = re.fullmatch(r"(\w+)\[(\d+)\]", type_)
        if array:
            if "init" in node and bare(node["inner"][0])["kind"] != "CXXConstructExpr":
                self.fail(node, "a local array can't have starting values")
            made = self.declare(node, alone=True)
            shared = f"{self.name}_{made}"  # one per function; safe because kernels never overlap
            self.scratch.append((shared, self.size_of(node, array[1]) * int(array[2])))
            self.values[node["id"]] = (Name(shared), array[1])
            return []
        if "init" not in node or type_ in self.structs and not bare(node["inner"][0]).get("inner"):
            self.fail(node, f"'{name}' needs a starting value")
        if type_ in self.structs:
            values = self.struct_value(node["inner"][0])
            fields = self.structs[type_]
            names = [self.fresh(f"{name}_{part}") for part, _, _ in fields]
            types = [LUAU_TYPES[kind] for _, kind, _ in fields]
            self.values[node["id"]] = {part: Name(made) for (part, _, _), made in zip(fields, names)}
            if len(values) != len(fields):  # a call that gives back every field
                return [Let(names, types, values[0])]
            return [Let([made], [kind], value) for made, kind, value in zip(names, types, values)]
        kind = LUAU_TYPES[self.simple_type(node, f"'{name}'")]
        value = self.expression(node["inner"][0])
        made = self.declare(node, alone)
        self.values[node["id"]] = Name(made)
        return [Let([made], [kind], value)]

    def assign(self, target, value, op=None):
        target = bare(target)
        spot = self.place(target)
        known = self.values.get(target["referencedDecl"]["id"]) if target["kind"] == "DeclRefExpr" else None
        if target["kind"] == "MemberExpr" and not spot:
            base = bare(target["inner"][0])
            fields = self.values.get(base["referencedDecl"]["id"]) if base["kind"] == "DeclRefExpr" else None
            if not isinstance(fields, dict):
                self.fail(target, "one part of a vec3 can't be changed; make a new vec3")
            known = fields[target["name"]]
        if isinstance(known, dict):
            values = self.struct_value(value)
            return [Assign([each.text for each in known.values()], values)]
        if spot and spot.type in self.structs:
            return self.store(spot, self.struct_value(value))
        if not known and not spot:
            self.fail(target, "this can't be changed")
        new = Number(1) if value is None else self.expression(value)
        if op:
            new = Binary(op, self.load(spot) if spot else known, new)
        return self.store(spot, [new]) if spot else [Assign([known.text], [new])]

    def loop(self, test_node, body):
        outer, self.pending = self.pending, []
        test = self.expression(test_node)
        first, self.pending = self.pending, outer
        if first:  # the test needs working out every time round
            return While(Boolean(True), first + [If(Unary("not ", test), [Jump("break")], [])] + body)
        return While(test, body)

    def for_loop(self, node):
        start, _, test, step, body = node["inner"]
        before = set(self.used), set(self.generated), list(self.pending), list(self.scratch)
        counted = self.counted_loop(start, test, step, body)
        if counted:
            return counted
        self.used, self.generated, self.pending, self.scratch = before
        if not start or not test or not step:
            self.fail(node, "a for loop needs all three parts; use while instead")
        if start["kind"] != "DeclStmt":
            self.pending += self.statement(start)
        else:
            for each in start["inner"]:  # these names live on after the loop, so they can't hide others
                self.pending += self.local(each, alone=True)
        inside = self.block(body)
        if has_continue(inside):
            self.fail(node, "'continue' only works in simple counting loops; use while instead")
        return [self.loop(test, inside + self.statement(step))]

    def counted_loop(self, start, test, step, body):
        """for (int i = a; i < b; i++) when nothing inside changes i or b."""
        if not (start and test and step) or start["kind"] != "DeclStmt" or len(start["inner"]) != 1:
            return None
        counter, compare, change = start["inner"][0], bare(test), bare(step)
        if counter.get("type", {}).get("qualType") != "int" or "init" not in counter or compare["kind"] != "BinaryOperator":
            return None
        is_counter = lambda each: bare(each).get("referencedDecl", {}).get("id") == counter["id"]
        amount = {"++": 1, "--": -1}.get(change.get("opcode"))
        if change["kind"] == "CompoundAssignOperator" and bare(change["inner"][1])["kind"] == "IntegerLiteral":
            amount = int(bare(change["inner"][1])["value"]) * {"+=": 1, "-=": -1}.get(change["opcode"], 0)
        if not amount or not is_counter(change["inner"][0]) or not is_counter(compare["inner"][0]):
            return None
        if compare["opcode"] not in (("<", "<=") if amount > 0 else (">", ">=")):
            return None
        ready = len(self.pending)
        first, last = self.expression(counter["inner"][0]), self.expression(compare["inner"][1])
        name = self.declare(counter)
        self.values[counter["id"]] = Name(name)
        inside = self.block(body)
        changed = assigned_names(inside)
        if name in changed or names_in(last) & (changed | {name}) or find(last, lambda each: isinstance(each, Load)) \
                or len(self.pending) != ready:
            return None
        if compare["opcode"] in ("<", ">"):
            nudge = 1 if amount > 0 else -1
            last = Number(last.value - nudge) if isinstance(last, Number) else \
                Binary("-" if nudge > 0 else "+", last, Number(1))
        return [Count(name, first, last, amount, inside)]

    # ---------- buffers ----------
    def place(self, node):
        """The buffer spot a node names, or None."""
        node = bare(node)
        inner = node.get("inner", [])
        array = None
        if node["kind"] == "CXXOperatorCallExpr" and self.callee(inner[0]) == "operator[]":
            array, index = bare(inner[1]), inner[2]
        elif node["kind"] == "ArraySubscriptExpr":
            array, index = bare(inner[0]), inner[1]
        if array:
            known = self.values.get(array.get("referencedDecl", {}).get("id"))
            if not isinstance(known, tuple):
                self.fail(node, "only View parameters and local arrays can be indexed")
            return Place(known[0], self.expression(index), self.size_of(node, known[1]), 0, known[1])
        if node["kind"] == "MemberExpr":
            base = self.place(inner[0])
            if base and base.type in self.structs:
                _, type_, offset = next(each for each in self.structs[base.type] if each[0] == node["name"])
                return Place(base.view, base.index, base.size, base.offset + offset, type_)
            if base:
                return Place(base.view, base.index, base.size, base.offset + "xyz".index(node["name"]) * 4, "float")
        return None

    def address(self, spot):
        if isinstance(spot.index, Number):
            return Number(spot.index.value * spot.size + spot.offset)
        start = Binary("*", spot.index, Number(spot.size))
        return Binary("+", start, Number(spot.offset)) if spot.offset else start

    def pieces(self, spot):
        """(address, type) for every number in a spot, in order."""
        fields = self.structs.get(spot.type, [("", spot.type, 0)])
        at = self.address(spot)
        if (len(fields) > 1 or fields[0][1] == "vec3") and not isinstance(at, Number):
            at = self.hold("at", "number", at)
        step = lambda by: at if by == 0 else Number(at.value + by) if isinstance(at, Number) else Binary("+", at, Number(by))
        return [[(step(offset + 4 * i), "float") for i in range(3)] if type_ == "vec3" else [(step(offset), type_)]
                for _, type_, offset in fields]

    def load_fields(self, spot):
        loads = [[Load(spot.view, at, type_) for at, type_ in piece] for piece in self.pieces(spot)]
        return [Call("vector.create", each) if len(each) == 3 else each[0] for each in loads]

    def load(self, spot):
        return self.load_fields(spot)[0]

    def store(self, spot, values):
        if len(self.structs.get(spot.type, [0])) != len(values):
            values = [Name(name) for name in self.unpack(spot.type, values[0])]
        out = []
        ready = [each if is_cheap(each) else None for each in values]
        pieces = self.pieces(spot)
        for i, (piece, value) in enumerate(zip(pieces, values)):
            if len(piece) == 3:
                value = ready[i] or self.hold("value", "vector", value)
                out += [Store(spot.view, at, type_, Member(value, part)) for (at, type_), part in zip(piece, "xyz")]
            else:
                if len(values) > 1 and not ready[i]:  # read everything before writing anything
                    value = self.hold("value", "number", value)
                out.append(Store(spot.view, piece[0][0], piece[0][1], value))
        return out

    def unpack(self, type_, call):
        fields = self.structs[type_]
        names = [self.fresh(part) for part, _, _ in fields]
        self.pending.append(Let(names, [LUAU_TYPES[kind] for _, kind, _ in fields], call))
        return names

    # ---------- expressions ----------
    def struct_value(self, node):
        """One expression per field, or a single call that returns them all."""
        node = bare(node)
        while node["kind"] == "CXXFunctionalCastExpr":
            node = bare(node["inner"][0])
        inner = node.get("inner", [])
        if node["kind"] == "InitListExpr":
            if any(each["kind"] == "ImplicitValueInitExpr" for each in inner) or not inner:
                self.fail(node, "every field of the struct needs a value")
            return [self.expression(each) for each in inner]
        spot = self.place(node)
        if spot:
            return self.load_fields(spot)
        if node["kind"] == "DeclRefExpr" and isinstance(self.values.get(node["referencedDecl"]["id"]), dict):
            return list(self.values[node["referencedDecl"]["id"]].values())
        if node["kind"] == "CallExpr":
            return [self.call(node)]
        self.fail(node, "this can't be used as a struct value")

    def expression(self, node):
        kind = node["kind"]
        inner = node.get("inner", [])
        if kind in REJECTED:
            self.fail(node, REJECTED[kind])
        if kind in ("ImplicitCastExpr", "CXXFunctionalCastExpr", "CStyleCastExpr", "CXXStaticCastExpr"):
            return self.cast(node, inner[0])
        if kind in WRAPPERS:
            return self.expression(inner[0])
        if kind in ("CompoundAssignOperator", "UnaryOperator") and node["opcode"] in ("++", "--", "+=", "-=", "*=", "/=") \
                or kind == "BinaryOperator" and node["opcode"] == "=":
            self.fail(node, "change variables on a line of their own, not inside an expression")
        type_ = self.simple_type(node)
        if kind == "FloatingLiteral":
            return Number(float(node["value"]))
        if kind == "IntegerLiteral":
            return Number(int(node["value"]))
        if kind == "CXXBoolLiteralExpr":
            return Boolean(node["value"])
        if kind == "DeclRefExpr":
            return self.reference(node)
        spot = self.place(node)
        if spot:
            return self.load(spot)
        if kind == "MemberExpr":
            base = bare(inner[0])
            known = self.values.get(base.get("referencedDecl", {}).get("id"))
            if isinstance(known, dict):
                return known[node["name"]]
            return Member(self.expression(inner[0]), node["name"])
        if kind == "CXXConstructExpr" and len(inner) == 1:
            return self.expression(inner[0])
        if kind == "InitListExpr":
            if len(inner) != 3 or any(each["kind"] == "ImplicitValueInitExpr" for each in inner):
                self.fail(node, "a vec3 needs all three parts")
            return Call("vector.create", [self.expression(each) for each in inner])
        if kind == "ConditionalOperator":
            return Select(self.expression(inner[0]), self.maybe(inner[1]), self.maybe(inner[2]))
        if kind == "UnaryOperator" and node["opcode"] in ("-", "!"):
            return Unary("not " if node["opcode"] == "!" else "-", self.expression(inner[0]))
        if kind == "BinaryOperator":
            op = self.operator(node, node["opcode"])
            left = self.expression(inner[0])
            return Binary(op, left, self.maybe(inner[1]) if op in ("and", "or") else self.expression(inner[1]))
        if kind == "CXXOperatorCallExpr":
            name = self.callee(inner[0])
            if name not in VECTOR_OPERATORS or len(inner) != 3:
                self.fail(node, f"'{name}' isn't supported on vec3")
            return Binary(VECTOR_OPERATORS[name], self.expression(inner[1]), self.expression(inner[2]))
        if kind == "CallExpr":
            return self.call(node)
        self.fail(node, f"this isn't supported ({kind}{' ' + node['opcode'] if 'opcode' in node else ''}, {type_})")

    def maybe(self, node):
        """An expression that might not be evaluated."""
        self.conditional += 1
        value = self.expression(node)
        self.conditional -= 1
        return value

    def operator(self, node, opcode):
        if opcode in ("/", "%") and self.type_name(node) == "int":
            self.fail(node, "C++ and Luau round whole-number division differently; use divideDown(a, b)")
        if opcode not in BINARY:
            self.fail(node, f"'{opcode}' isn't supported")
        return BINARY[opcode]

    def cast(self, node, value):
        how = node.get("castKind")
        plain = value
        while plain["kind"] in ("ParenExpr", "ConstantExpr"):
            plain = plain["inner"][0]
        if how in ("IntegralToFloating", "FloatingCast"):  # 0 or 0.5 where a float is wanted
            sign = 1
            if plain["kind"] == "UnaryOperator" and plain["opcode"] == "-":
                sign, plain = -1, plain["inner"][0]
            if plain["kind"] in ("IntegerLiteral", "FloatingLiteral"):
                self.simple_type(node)
                return Number(sign * float(plain["value"]))
            self.fail(node, "this mixes in int or double maths; use float throughout (add 'f' to numbers like 0.5f)")
        if how in ("LValueToRValue", "NoOp", "ConstructorConversion"):
            return self.expression(value)
        self.fail(node, f"this conversion isn't supported ({how})")

    def callee(self, node):
        while node["kind"] in ("ImplicitCastExpr", "ParenExpr"):
            node = node["inner"][0]
        if node["kind"] != "DeclRefExpr" or node["referencedDecl"]["kind"] not in ("FunctionDecl", "CXXMethodDecl"):
            self.fail(node, "only named functions can be called")
        return node["referencedDecl"]["name"]

    def call(self, node):
        inner = node["inner"]
        name = self.callee(inner[0])
        if name not in CALLS and name not in ("divideDown", "asFloat") and name not in self.functions:
            self.fail(node, f"'{name}' can't be called here; it must be in dialect.h or defined above "
                            "(functions can't call themselves)")
        args = []
        for each in inner[1:]:
            plain = bare(each)
            known = self.values.get(plain.get("referencedDecl", {}).get("id"))
            args.append(known[0] if isinstance(known, tuple) else self.expression(each))
        if name == "divideDown":
            return Binary("//", *args)
        if name == "asFloat":  # Luau has one kind of number
            return args[0]
        if name in CALLS:
            return Call(CALLS[name], args)
        return self.inline(self.functions[name], args) or Call(self.functions[name].name, args, kernel=True)

    def inline(self, function, args):
        """Writes a helper out in place if it is a straight run of locals and one result."""
        *steps, last = function.body or [None]
        if function.exported or function.scratch or not isinstance(last, Return) or len(last.values) != 1 \
                or not all(isinstance(each, Let) for each in steps):
            return None
        simple = all(is_cheap(arg) for arg in args)
        if self.conditional and (steps or not simple):
            return None  # don't do work early that might never be needed
        swap = {}
        for (name, type_), arg in zip(function.params, args):
            swap[name] = arg if is_cheap(arg) else self.hold(name, type_, arg)
        change = lambda each: swap.get(each.text, each) if isinstance(each, Name) else each
        for each in steps:
            value = rebuild(each.value, change)
            for name in each.names:
                swap[name] = Name(self.fresh(name))
            self.pending.append(Let([swap[name].text for name in each.names], each.types, value))
        return rebuild(last.values[0], change)

    def reference(self, node):
        target = node["referencedDecl"]
        known = self.values.get(target["id"])
        if known is None and target["name"] in CONSTANTS:
            return Name(CONSTANTS[target["name"]])
        if not isinstance(known, Name):
            self.fail(node, f"'{target['name']}' can't be used here")
        return known


# ---------- tidying up ----------
def optimise(module):
    def flatten(value):
        if isinstance(value, Call) and value.target in FLATTEN:
            args = []
            for arg in value.args:
                args += arg.args if isinstance(arg, Call) and arg.target == value.target else [arg]
            return Call(value.target, args)
        return value

    called = set()

    def note(value):
        if isinstance(value, Call) and value.kernel:
            called.add(value.target)
        return value

    for function in reversed(module.functions):  # callers come after what they call
        function.body = rebuild_block(function.body, flatten)
        while drop_unused(function):
            pass
        if function.exported or function.name in called:
            rebuild_block(function.body, note)
    module.functions = [f for f in module.functions if f.exported or f.name in called]
    return module


def drop_unused(function):
    """Removes locals nothing reads, such as struct fields that are never used."""
    needed = assigned_names(function.body)

    def note(value):
        if isinstance(value, Name):
            needed.add(value.text)
        return value
    rebuild_block(function.body, note)
    dropped = False

    def clean(block):
        nonlocal dropped
        out = []
        for each in block:
            if isinstance(each, Let) and not needed & set(each.names) \
                    and not find(each.value, lambda value: isinstance(value, Call) and value.kernel):
                dropped = True
                continue
            if isinstance(each, If):
                each = If(each.test, clean(each.yes), clean(each.no))
            elif isinstance(each, While):
                each = While(each.test, clean(each.body))
            elif isinstance(each, Count):
                each = Count(each.name, each.first, each.last, each.step, clean(each.body))
            out.append(each)
        return out
    function.body = clean(function.body)
    return dropped


# ---------- writing Luau ----------
def number_text(value):
    """Whole numbers exactly; otherwise the shortest text that gives the same 32-bit float."""
    if isinstance(value, int):
        return str(value)
    want = struct.pack("f", value)
    for digits in range(1, 18):
        text = f"{value:.{digits}g}"
        if struct.pack("f", float(text)) == want:
            break
    if "e" in text:
        base, power = text.split("e")
        plain = f"{float(text):f}".rstrip("0").rstrip(".")
        return plain if 0 <= int(power) < 16 else f"{base}e{int(power)}"
    return text


class Writer:
    WIDTH = 120

    def __init__(self, module, name):
        self.module, self.name = module, name
        self.exported = {f.name for f in module.functions if f.exported}
        self.out = []

    def strength(self, value):
        if isinstance(value, Binary):
            return PRECEDENCE[value.op]
        if isinstance(value, Unary) or isinstance(value, Number) and value.value < 0:
            return UNARY_PRECEDENCE
        return 0 if isinstance(value, Select) else ATOM

    def text(self, value, least=0):
        """least is the binding strength needed to go without brackets."""
        if isinstance(value, Number):
            text = number_text(value.value)
        elif isinstance(value, Boolean):
            text = "true" if value.value else "false"
        elif isinstance(value, Name):
            text = value.text
        elif isinstance(value, Member):
            text = f"{self.text(value.base, ATOM)}.{value.part}"
        elif isinstance(value, Load):
            text = f"buffer.read{'f32' if value.type == 'float' else 'i32'}({self.text(value.view)}, {self.text(value.address)})"
        elif isinstance(value, Unary):
            inside = self.text(value.value, UNARY_PRECEDENCE)
            text = value.op + (f"({inside})" if inside.startswith("-") else inside)  # "--" starts a comment
        elif isinstance(value, Binary):
            strength = PRECEDENCE[value.op]
            text = f"{self.text(value.left, strength)} {value.op} {self.text(value.right, strength + 1)}"
        elif isinstance(value, Select):
            text = f"if {self.text(value.test)} then {self.text(value.yes)} else {self.text(value.no)}"
        else:
            target = f"{self.name}.{value.target}" if value.kernel and value.target in self.exported else value.target
            text = f"{target}({', '.join(self.text(arg) for arg in value.args)})"
        return f"({text})" if self.strength(value) < least else text

    def line(self, depth, text):
        self.out.append("\t" * depth + text if text else "")

    def expression_line(self, depth, start, value):
        whole = start + self.text(value)
        if len(whole) + depth * 4 > self.WIDTH and isinstance(value, Call):
            opening = whole[:whole.index("(", len(start)) + 1]
            self.line(depth, opening)
            for i, arg in enumerate(value.args):
                self.line(depth + 1, self.text(arg) + ("," if i + 1 < len(value.args) else ""))
            self.line(depth, ")")
        else:
            self.line(depth, whole)

    def block(self, body, depth):
        for each in body:
            if isinstance(each, Let):
                names = ", ".join(f"{name}: {type_}" for name, type_ in zip(each.names, each.types))
                self.expression_line(depth, f"local {names} = ", each.value)
            elif isinstance(each, Assign):
                values = each.values
                self.expression_line(depth, f"{', '.join(each.names)} = ", values[0]) if len(values) == 1 else \
                    self.line(depth, f"{', '.join(each.names)} = {', '.join(self.text(value) for value in values)}")
            elif isinstance(each, Store):
                kind = "f32" if each.type == "float" else "i32"
                self.line(depth, f"buffer.write{kind}({self.text(each.view)}, {self.text(each.address)}, {self.text(each.value)})")
            elif isinstance(each, Do):
                self.expression_line(depth, "", each.call)
            elif isinstance(each, Return):
                if len(each.values) == 1:
                    self.expression_line(depth, "return ", each.values[0])
                else:
                    self.line(depth, f"return {', '.join(self.text(value) for value in each.values)}".rstrip())
            elif isinstance(each, Jump):
                self.line(depth, each.word)
            elif isinstance(each, While):
                self.line(depth, f"while {self.text(each.test)} do")
                self.block(each.body, depth + 1)
                self.line(depth, "end")
            elif isinstance(each, Count):
                step = f", {each.step}" if each.step != 1 else ""
                self.line(depth, f"for {each.name} = {self.text(each.first)}, {self.text(each.last)}{step} do")
                self.block(each.body, depth + 1)
                self.line(depth, "end")
            else:
                self.line(depth, f"if {self.text(each.test)} then")
                self.block(each.yes, depth + 1)
                while len(each.no) == 1 and isinstance(each.no[0], If):
                    each = each.no[0]
                    self.line(depth, f"elseif {self.text(each.test)} then")
                    self.block(each.yes, depth + 1)
                if each.no:
                    self.line(depth, "else")
                    self.block(each.no, depth + 1)
                self.line(depth, "end")

    def function(self, function):
        for name, size in function.scratch:
            self.line(0, f"local {name}: buffer = buffer.create({size}) -- reused by every call; nothing here yields")
        if function.scratch:
            self.line(0, "")
        for note in function.notes:
            self.line(0, f"-- {note}".rstrip())
        self.line(0, f"-- C++: {os.path.basename(self.module.source)}:{function.line}")
        opening = f"function {self.name}.{function.name}(" if function.exported else f"local function {function.name}("
        params = [f"{name}: {type_}" for name, type_ in function.params]
        result = function.results[0] if len(function.results) == 1 else f"({', '.join(function.results)})"
        whole = f"{opening}{', '.join(params)}): {result}"
        if len(whole) > self.WIDTH:
            self.line(0, opening)
            for i, param in enumerate(params):
                self.line(1, param + ("," if i + 1 < len(params) else ""))
            self.line(0, f"): {result}")
        else:
            self.line(0, whole)
        self.block(function.body, 1)
        self.line(0, "end")
        self.line(0, "")

    def write(self):
        for text in ("--!strict", "--!native", "--!optimize 2",
                     f"-- Made by kernelc from {os.path.basename(self.module.source)}. Change the C++, not this file."):
            self.line(0, text)
        for note in self.module.notes:
            self.line(0, f"-- {note}".rstrip())
        for name, type_, value in self.module.constants:
            self.expression_line(0, f"local {name}: {type_} = ", value)
        if self.module.constants:
            self.line(0, "")
        self.line(0, f"local {self.name} = {{}}")
        self.line(0, "")
        for function in self.module.functions:
            self.function(function)
        self.line(0, f"return {self.name}")
        return "\n".join(self.out) + "\n"


def compile_file(path, name=None):
    stem = os.path.splitext(os.path.basename(path))[0]
    return Writer(optimise(Reader(path).read()), name or stem[0].upper() + stem[1:]).write()


def main():
    options = argparse.ArgumentParser(description="Turns C++ lighting kernels into strict Luau.")
    options.add_argument("source")
    options.add_argument("-o", "--output", help="where to write the Luau; printed if left out")
    options.add_argument("--name", help="module name; taken from the file name if left out")
    chosen = options.parse_args()
    try:
        luau = compile_file(chosen.source, chosen.name)
    except KernelError as problem:
        print(problem, file=sys.stderr)
        return 1
    if chosen.output:
        os.makedirs(os.path.dirname(os.path.abspath(chosen.output)), exist_ok=True)
        with open(chosen.output, "w", encoding="utf8", newline="\n") as file:
            file.write(luau)
    else:
        print(luau, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
