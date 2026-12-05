// Minimal stand-in for libdocc_llvm_pass.so. It defines the options the docc linker driver passes and prints their
// values from the link-time pipeline. The ParseArguments callback is included verbatim from the patched plugin.cpp.
#include <llvm/Config/llvm-config.h>
#include <llvm/IR/PassManager.h>
#include <llvm/Passes/PassBuilder.h>
#if LLVM_VERSION_MAJOR >= 22
#include <llvm/Plugins/PassPlugin.h>
#else
#include <llvm/Passes/PassPlugin.h>
#endif
#include <llvm/ADT/STLExtras.h>
#include <llvm/Support/CommandLine.h>
#include <llvm/Support/Error.h>
#include <llvm/Support/raw_ostream.h>

#include <string>

static llvm::cl::opt<std::string> docc_root("docc-root");
static llvm::cl::opt<std::string> docc_link("docc-link");
static llvm::cl::opt<std::string> docc_combined_index("docc-combined-index");
static llvm::cl::opt<std::string> docc_combined_lib_index("docc-combined-lib-index");
static llvm::cl::opt<bool> docc_einsum("docc-einsum");
static llvm::cl::opt<std::string> print_globalcfgs("print-globalcfgs");

// LLVM 24 split PassInfoMixin into RequiredPassInfoMixin and OptionalPassInfoMixin (llvm/llvm-project#223818)
#if LLVM_VERSION_MAJOR >= 24
struct ReportPass : llvm::RequiredPassInfoMixin<ReportPass> {
#else
struct ReportPass : llvm::PassInfoMixin<ReportPass> {
    static bool isRequired() { return true; }
#endif
    llvm::PreservedAnalyses run(llvm::Module&, llvm::ModuleAnalysisManager&) {
        llvm::errs() << "plugin saw: docc-einsum=" << docc_einsum << " print-globalcfgs=" << print_globalcfgs
                     << " docc-combined-index=" << docc_combined_index << "\n";
        return llvm::PreservedAnalyses::all();
    }
};

#include "parse_plugin_arguments.inc"

extern "C" LLVM_ATTRIBUTE_WEAK ::llvm::PassPluginLibraryInfo llvmGetPassPluginInfo() {
    ::llvm::PassPluginLibraryInfo info = {
        .APIVersion = LLVM_PLUGIN_API_VERSION,
        .PluginName = "DOCC",
        .PluginVersion = "test",
        .RegisterPassBuilderCallbacks = [](llvm::PassBuilder& PB) {
            PB.registerOptimizerLastEPCallback(
                [](llvm::ModulePassManager& MPM, llvm::OptimizationLevel, llvm::ThinOrFullLTOPhase) {
                    MPM.addPass(ReportPass());
                }
            );
        }
    };
#if LLVM_PLUGIN_API_VERSION >= 3
    info.ParseArguments = parse_plugin_arguments;
#endif
    return info;
}
