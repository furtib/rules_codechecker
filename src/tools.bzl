# Copyright 2023 Ericsson AB
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Toolchain setup for python and CodeChecker
Provide tools used by more rulesets.
"""

def _bundled_codechecker_dist(repository_ctx):
    """Return the path of the bundled standalone CodeChecker, or None.

    The bundle is created by codechecker/package.sh and contains the
    CodeChecker 'standalone_package' build with --self-contained support.
    """
    root = repository_ctx.path(Label("//:MODULE.bazel")).dirname
    dist = root.get_child("codechecker").get_child("dist")
    if dist.get_child("CodeChecker").get_child("bin").get_child("CodeChecker").exists:
        return dist
    return None

def _codechecker_local_repository_impl(repository_ctx):
    bundled_dist = _bundled_codechecker_dist(repository_ctx)
    if bundled_dist:
        # Expose the whole bundle (package + venv) in this repository
        repository_ctx.symlink(bundled_dist, "codechecker_dist")
        codechecker_bin_path = repository_ctx.path("codechecker_dist/CodeChecker/bin/CodeChecker")
    else:
        codechecker_bin_path = repository_ctx.which("CodeChecker")
    if not codechecker_bin_path:
        fail("ERROR! CodeChecker is not detected")
    result = repository_ctx.execute([str(codechecker_bin_path), "version", "-o", "json"])
    if result.return_code != 0:
        fail("Failed to query CodeChecker version")
    version_output = result.stdout.strip()
    full_version_data = json.decode(version_output)
    codechecker_version = full_version_data.get("analyzer", {}).get("base_package_version")
    if codechecker_version == None:
        fail("CodeChecker version could not be parsed!")
    clang_bin_path = repository_ctx.which("clang")
    if not clang_bin_path:
        fail("ERROR! Clang is not detected")
    clang_tidy_bin_path = repository_ctx.which("clang-tidy")
    if not clang_tidy_bin_path:
        fail("ERROR! Clang-tidy is not detected")

    defs = "CODECHECKER_BIN_PATH = '{}'\n".format(codechecker_bin_path)
    defs += "CLANG_BIN_PATH = '{}'\n".format(clang_bin_path)
    defs += "CLANG_TIDY_BIN_PATH = '{}'\n".format(clang_tidy_bin_path)
    defs += "BAZEL_VERSION = '{}'\n".format(native.bazel_version)
    defs += "CODECHECKER_VERSION = '{}'\n".format(codechecker_version)

    # True if the bundled CodeChecker is used, which supports
    # --self-contained and --trim-path-prefix together.
    defs += "CODECHECKER_STANDALONE = {}\n".format(bool(bundled_dist))
    repository_ctx.file(
        repository_ctx.path("defs.bzl"),
        content = defs,
        executable = False,
    )

    if bundled_dist:
        codechecker_srcs = "codechecker_dist/CodeChecker/bin/CodeChecker"
        codechecker_data = 'glob(["codechecker_dist/**"])'
    else:
        repository_ctx.symlink(codechecker_bin_path, "codechecker_bin")
        codechecker_srcs = "codechecker_bin"
        codechecker_data = "[]"
    repository_ctx.symlink(clang_bin_path, "clang_bin")
    repository_ctx.symlink(clang_tidy_bin_path, "clang_tidy_bin")

    repository_ctx.file(
        repository_ctx.path("BUILD"),
        content = """
filegroup(
    name = "CodeChecker",
    srcs = ["{codechecker_srcs}"],
    data = {codechecker_data},
    visibility = ["//visibility:public"],
)
filegroup(
    name = "clang",
    srcs = ["clang_bin"],
    visibility = ["//visibility:public"],
)
filegroup(
    name = "clang_tidy",
    srcs = ["clang_tidy_bin"],
    visibility = ["//visibility:public"],
)
        """.format(
            codechecker_srcs = codechecker_srcs,
            codechecker_data = codechecker_data,
        ),
        executable = False,
    )

default_codechecker_tools = repository_rule(
    attrs = {},
    local = True,
    doc = "Generate repository for default CodeChecker tools",
    implementation = _codechecker_local_repository_impl,
)

# buildifier: disable=unused-variable
# This parameter is provided, regardless if we use it or not
def register_default_codechecker_tools(ctx = None):
    default_codechecker_tools(name = "default_codechecker_tools")

# Define the extension here
module_register_default_codechecker_tools = module_extension(
    implementation = register_default_codechecker_tools,
)
