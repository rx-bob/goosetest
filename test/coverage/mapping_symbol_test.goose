// Coverage symbol normalization tests cover namespace lengths, instance suffixes, and exclusions.
namespace coverage_mapping_symbol_test;

import std;

import goosetest;
import src.coverage.mapping_symbol;

fn invalid(name: const u8[:]) -> bool {
    let value = coverage::mapping_normalize(name);
    return !value.valid;
}

fn test_normalize_symbols(outer: goosetest::Test&) {
    let namespaced = coverage::mapping_normalize("coverage_source_add_g8_1830");
    assert(namespaced.valid);
    assert(namespaced.namespaced);
    assert(namespaced.base == "coverage_source_add");
    assert(namespaced.namespace_name == "coverage");
    let instance = coverage::mapping_normalize("alpha_beta_g5_7");
    assert(instance.valid);
    assert(instance.namespaced);
    assert(instance.base == "alpha_beta");
    assert(instance.namespace_name == "alpha");
    let short = coverage::mapping_normalize("a_b_c_g1");
    assert(short.namespaced);
    assert(short.namespace_name == "a");
    let long = coverage::mapping_normalize("a_b_c_g3");
    assert(long.namespaced);
    assert(long.namespace_name == "a_b");
    let global = coverage::mapping_normalize("main_g");
    assert(global.valid);
    assert(!global.namespaced);
    assert(global.base == "main");
    let global_instance = coverage::mapping_normalize("main_g_7");
    assert(global_instance.valid);
    assert(!global_instance.namespaced);
    assert(global_instance.base == "main");
    let global_underscore = coverage::mapping_normalize("foo_g_7");
    assert(global_underscore.valid);
    assert(!global_underscore.namespaced);
    assert(global_underscore.base == "foo");
    assert(invalid("goosetest_generated_run_all_g19"));
    assert(invalid("goosetest_generated_dispatch_0_0_run_g32"));
    assert(invalid("gs_panic"));
    assert(invalid("GS_DIVOPS_S"));
    assert(invalid("__llvm_profile_write_file"));
    assert(invalid("gt_process_run"));
    assert(invalid("gt_case_0"));
    assert(invalid("gt_suite_0_before"));
    assert(invalid("gt_run_all"));
    assert(invalid("gt_finish_completion"));
    assert(invalid("gt_source_path"));
    assert(invalid("process_Outcome_g7_Exited_g_k"));
    assert(invalid("alpha_beta_g12"));
    assert(invalid("foo_g7"));
    assert(invalid("_g"));
}
