// Coverage symbol normalization validates Goose C names, namespace lengths, and generated exclusions.
namespace coverage;

struct ResolvedSymbol {
    base: const u8[:] = "",
    namespace_name: const u8[:] = "",
    namespaced: bool = false,
    valid: bool = false,
}

fn mapping_starts(value: const u8[:], prefix: const u8[:]) -> bool {
    if prefix.len > value.len {
        return false;
    }
    var at = 0;
    while at < prefix.len {
        if value[at] != prefix[at] {
            return false;
        }
        at += 1;
    }
    return true;
}

fn mapping_ignored_prefix(name: const u8[:]) -> bool {
    return mapping_starts(name, "gs_") || mapping_starts(name, "GS_") || mapping_starts(name, "__")
        || mapping_starts(name, "gt_") || mapping_starts(name, "goosetest_generated_");
}

fn mapping_digits_end(value: const u8[:], start: i64) -> i64 {
    var at = start;
    while at < value.len && value[at] >= '0' && value[at] <= '9' {
        at += 1;
    }
    return at;
}

fn mapping_digits_value(value: const u8[:], start: i64, end: i64) -> i64 {
    var at = start;
    var result: i64 = 0;
    while at < end {
        if result < 1000000 {
            result = result * 10 + (value[at] - '0');
        }
        at += 1;
    }
    return result;
}

fn mapping_namespaced(name: const u8[:]) -> ResolvedSymbol {
    var at = name.len;
    while at >= 2 {
        if name[at - 2] == '_' && name[at - 1] == 'g' {
            let digits = mapping_digits_end(name, at);
            if digits > at {
                var suffix_end = digits;
                if digits < name.len && name[digits] == '_' {
                    let instance = mapping_digits_end(name, digits + 1);
                    if instance > digits + 1 && instance == name.len {
                        suffix_end = name.len;
                    }
                }
                if suffix_end == name.len {
                    let namespace_length = mapping_digits_value(name, at, digits);
                    let base_end = at - 2;
                    if namespace_length > 0 && namespace_length < base_end
                        && name[namespace_length] == '_' {
                        return ResolvedSymbol {
                            base: name[0..base_end],
                            namespace_name: name[0..namespace_length],
                            namespaced: true,
                            valid: true,
                        };
                    }
                }
            }
        }
        at -= 1;
    }
    return ResolvedSymbol {
        ..
    };
}

fn mapping_global(name: const u8[:]) -> ResolvedSymbol {
    var digits_start = name.len;
    while digits_start > 0 && name[digits_start - 1] >= '0' && name[digits_start - 1] <= '9' {
        digits_start -= 1;
    }
    if digits_start < name.len && digits_start >= 3 && name[digits_start - 3] == '_'
        && name[digits_start - 2] == 'g' && name[digits_start - 1] == '_' {
        let base_end = digits_start - 3;
        if base_end > 0 {
            return ResolvedSymbol {
                base: name[0..base_end],
                valid: true,
            };
        }
    }
    if name.len >= 2 && name[name.len - 2] == '_' && name[name.len - 1] == 'g' {
        let base_end = name.len - 2;
        if base_end > 0 {
            return ResolvedSymbol {
                base: name[0..base_end],
                valid: true,
            };
        }
    }
    return ResolvedSymbol {
        ..
    };
}

fn mapping_after_file(name: const u8[:]) -> const u8[:] {
    var at = 0;
    while at < name.len && name[at] != ':' {
        at += 1;
    }
    if at < name.len && at + 1 < name.len {
        return name[at + 1..];
    }
    return name;
}

fn mapping_normalize(name: const u8[:]) -> ResolvedSymbol {
    let symbol = mapping_after_file(name);
    if symbol.len == 0 || mapping_ignored_prefix(symbol) {
        return ResolvedSymbol {
            ..
        };
    }
    let namespaced = mapping_namespaced(symbol);
    if namespaced.valid {
        if mapping_starts(namespaced.namespace_name, "goosetest_generated") {
            return ResolvedSymbol {
                ..
            };
        }
        return namespaced;
    }
    return mapping_global(symbol);
}
