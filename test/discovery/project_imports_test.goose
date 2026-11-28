// Zero-root project harvesting: package declarations, comments and strings, duplicates, sidecar.
namespace project_imports_test;

import os;

import goosetest;
import src.discovery.project_imports;
import test_support.filesystem;
import test_support.selfhost;

// The quoted string and the nested body hold import-shaped text that must stay invisible.
let EXTRACTION: const u8[:] = """
namespace app;
// import commented from "vendor/commented";
/* import blocked from "vendor/blocked"; */
import goosetest from "../goosetest";
import helper from "packages/helper";
import std;
import src.thing;
fn main() {
    let quoted = "import smuggled from \"vendor/smuggled\";";
    import nested from "vendor/nested";
}
struct Box {
    value: i32,
}
""";

fn with_imports<F>() {
    var packages: project_imports::Package[>..] = [];
    var texts: u8[>..] = [];
    var sidecar: u8[>..] = [];
    var buffers = project_imports::Buffers {
        packages: packages,
        texts: texts,
        main_build: sidecar,
    };
    var imports = project_imports::new_imports(buffers);
    F(imports);
}

fn test_extraction(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "extraction");
    filesystem_support::write(root, "main.goose", EXTRACTION);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.packages.len == 2);
        assert(project_imports::package_name(imports, 0) == "goosetest");
        assert(project_imports::package_source(imports, 0) == "../goosetest");
        assert(project_imports::package_name(imports, 1) == "helper");
        assert(project_imports::package_source(imports, 1) == "packages/helper");
        assert(!imports.has_main_build);
        assert(project_imports::main_build_text(imports).len == 0);
    }
    // A raw string is one token, so its text can never be read as a declaration.
    var raw_source: u8[>..] = [];
    raw_source.append("import goosetest from \"../goosetest\";\n");
    raw_source.append("let body = \"\"\"import fake from \"vendor/fake\";\"\"\";\n");
    filesystem_support::write(root, "main.goose", raw_source);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.packages.len == 1);
        assert(project_imports::package_name(imports, 0) == "goosetest");
    }
}

// A repeat of the same declaration is deduplicated; a second, different source is ambiguous.
fn test_duplicates(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "duplicates");
    filesystem_support::write(root, "main.goose",
        "import goosetest from \"../goosetest\";\nimport goosetest from \"../goosetest\";\n");
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.packages.len == 1);
        assert(project_imports::package_source(imports, 0) == "../goosetest");
    }
    filesystem_support::write(root, "main.goose",
        "import goosetest from \"../goosetest\";\nimport goosetest from \"../other\";\n");
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) != 0);
        assert(imports.error == project_imports::Issue.DuplicatePackage);
        assert(imports.location.line == 2);
        assert(project_imports::message(imports.error) == "a package is declared twice with different sources");
    }
}

// Malformed declarations fail with the declaration's own line; ordinary imports never do.
fn test_malformed(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "malformed");
    let invalid: const u8[:][6] = [
        "import goosetest from \"\";\n",
        "import if from \"vendor/keyword\";\n",
        "import 1name from \"vendor/number\";\n",
        "import goosetest from \"vendor/path\"\n",
        "import goosetest from vendor.path;\n",
        "\nimport goosetest from \"unterminated;\n",
    ];
    for source, index in invalid {
        filesystem_support::write(root, "main.goose", source);
        with_imports() {
            imports =>
            project_imports::harvest(imports, root);
            assert(project_imports::status(imports) != 0);
            if index == 5 {
                assert(imports.error == project_imports::Issue.FacadeLex);
                assert(imports.location.line == 2);
            } else {
                assert(imports.error == project_imports::Issue.InvalidDeclaration);
            }
            assert(imports.packages.len == 0);
        }
    }
    filesystem_support::write(root, "main.goose", "import std;\nimport src.thing;\nfn main() {}\n");
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.packages.len == 0);
    }
}

// A library-only project harvests nothing and succeeds; the sidecar is read verbatim.
fn test_sidecar(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "sidecar");
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.packages.len == 0);
        assert(!imports.has_main_build);
    }
    let build = "c_sources = [\"native/support.c\"];\n";
    filesystem_support::write(root, "main.build", build);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(project_imports::status(imports) == 0);
        assert(imports.has_main_build);
        assert(project_imports::main_build_text(imports) == build);
    }
}

// Links, directories, and oversized files are refused rather than followed or truncated.
fn test_refusals(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "refusals");
    filesystem_support::write(root, "real.goose", "fn main() {}\n");
    assert(filesystem_support::symlink("real.goose", str(root, "/main.goose")) == 0);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.FacadeSymlink);
    }
    assert(delete_file(str(root, "/main.goose")));
    assert(make_dir(str(root, "/main.goose")));
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.FacadeSpecial);
    }
    assert(delete_dir(str(root, "/main.goose")));
    filesystem_support::write(root, "real.build", "c_sources = [];\n");
    assert(filesystem_support::symlink("real.build", str(root, "/main.build")) == 0);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.SidecarSymlink);
    }
    assert(delete_file(str(root, "/main.build")));
    assert(make_dir(str(root, "/main.build")));
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.SidecarSpecial);
    }
    assert(delete_dir(str(root, "/main.build")));
    var oversized: u8[>..] = [];
    oversized.push('/');
    for index in 0..1048577 {
        oversized.push('x');
    }
    filesystem_support::write(root, "main.goose", oversized);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.FacadeSize);
    }
    assert(delete_file(str(root, "/main.goose")));
    filesystem_support::write(root, "main.build", oversized);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.SidecarSize);
    }
}

fn test_limits(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = filesystem_support::project(parent, "limits");
    var source: u8[>..] = [];
    for index in 0..65 {
        source.append("import package_");
        source.append(str(index));
        source.append(" from \"vendor/module\";\n");
    }
    filesystem_support::write(root, "main.goose", source);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.PackageLimit);
        assert(imports.limit == 64);
    }
    var long_source: u8[>..] = [];
    for index in 0..64 {
        long_source.append("import package_");
        long_source.append(str(index));
        long_source.append(" from \"");
        for position in 0..1024 {
            long_source.push('x');
        }
        long_source.append("\";\n");
    }
    filesystem_support::write(root, "main.goose", long_source);
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.TextLimit);
        assert(imports.limit == 65536);
    }
}

fn test_missing_project(outer: goosetest::Test&) {
    let parent = selfhost_support::scratch(outer);
    let root = str(parent, "/absent");
    with_imports() {
        imports =>
        project_imports::harvest(imports, root);
        assert(imports.error == project_imports::Issue.OpenProject);
        assert(imports.system_error != 0);
    }
}
