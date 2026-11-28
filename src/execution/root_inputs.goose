// Assemble the zero-root inputs the generated runner inherits from configuration and
// main.goose, without letting either source silently shadow the other.
namespace root_inputs;

import std;

import src.config.model;
import src.discovery.project_imports;

let MAX_PACKAGES = 64;

// A configured hook names one importable module and one function inside it. The module's
// last dot segment is the namespace the generated call uses.
struct Hook {
    import_path: const u8[:] = "",
    namespace_name: const u8[:] = "",
    fn_name: const u8[:] = "",
}

struct Package {
    name: const u8[:],
    source: const u8[:],
}

// Configuration validation already guarantees at most one "::" and identifier segments;
// splitting only decides where the module path, namespace and function begin.
fn hook(value: const u8[:]) -> Hook {
    var separator: i64 = -1;
    for index in 0..value.len - 1 {
        if value[index] == ':' && value[index + 1] == ':' {
            separator = index;
            break;
        }
    }
    if separator <= 0 || separator + 2 >= value.len {
        return Hook {
        };
    }
    let import_path = value[..separator];
    var dot: i64 = 0;
    for index in 0..import_path.len {
        if import_path[index] == '.' {
            dot = index + 1;
        }
    }
    return Hook {
        import_path: import_path,
        namespace_name: import_path[dot..],
        fn_name: value[separator + 2..],
    };
}

// Declared packages keep their deterministic order: target overrides top level, and both
// override a harvested main.goose declaration of the same name. Harvested names that are
// not declared follow in facade order.
fn merge_packages(configuration: config::Configuration&, target_index: i64,
    imports: project_imports::Imports&, out: Package[>..]&) -> bool {
    assert(out.len == 0);
    var declared: config::Package[>..] = [];
    config::effective_packages(configuration, target_index, declared);
    for entry in declared {
        let name = config::text_value(configuration, entry.name);
        if contains(out, name) {
            continue;
        }
        if out.len >= MAX_PACKAGES {
            return false;
        }
        out.push(Package {
                name: name,
                source: config::text_value(configuration, entry.source),
            });
    }
    for index in 0..imports.packages.len {
        let name = project_imports::package_name(imports, index);
        if contains(out, name) {
            continue;
        }
        if out.len >= MAX_PACKAGES {
            return false;
        }
        out.push(Package {
                name: name,
                source: project_imports::package_source(imports, index),
            });
    }
    return true;
}

fn contains(packages: Package[:], name: const u8[:]) -> bool {
    for entry in packages {
        if entry.name == name {
            return true;
        }
    }
    return false;
}
