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
Codechecker wrapper script for per-file analysis
"""

import argparse
import os
import plistlib
import re
import shutil
import subprocess
from dataclasses import dataclass
from common import (
    check_results, fail, parse, setup_logging, build_env
)

# Directory created by 'CodeChecker analyze --self-contained'
SOURCES_DIR_NAME = "sources"


@dataclass
class Config:  # pylint: disable=too-many-instance-attributes
    """Configuration parsed from command-line arguments."""

    execution_mode: str
    severities: str
    codechecker_bin: str
    compile_commands: str
    codechecker_args: str
    config_file: str
    data_dir: str
    file_path: str
    log_file: str
    skip_file: str
    metadata_file: str
    analyzer_plist_paths: list
    verbosity: str
    clang: str
    clang_tidy: str
    env: list
    self_contained: bool = False
    trim_path_prefix: str = ""
    sources_dir: str = ""

def parse_args(argv=None):
    """Parse command-line arguments and return a Config instance."""
    parser = argparse.ArgumentParser(
        description="CodeChecker per-file analysis wrapper"
    )
    parser.add_argument("--mode", required=True, help="Execution mode")
    parser.add_argument(
        "--codechecker", required=False, help="Path to CodeChecker binary"
    )
    parser.add_argument("--verbosity", default="INFO", help="Log level")
    parser.add_argument(
        "--commands", required=False, help="Path to compile_commands.json"
    )
    parser.add_argument(
        "--analyze", default="", help="CodeChecker analyze arguments"
    )
    parser.add_argument("--config", required=False, help="Path to config file")
    parser.add_argument(
        "--data_dir", required=True, help="Output directory for CodeChecker"
    )
    parser.add_argument(
        "--file", required=False, help="Path to the file to be analyzed"
    )
    parser.add_argument(
        "--severities", required=False, help="Severities to check"
    )
    parser.add_argument("--log", required=False, help="Path to the log file")
    parser.add_argument("--skip", required=False, help="Path to the skip file")
    parser.add_argument(
        "--metadata", required=False, help="Path to the metadata file"
    )
    parser.add_argument(
        "--analyzer_plists",
        required=False,
        help="Semicolon-separated list of analyzer,plist_path pairs",
    )
    parser.add_argument(
        "--clang",
        required=False,
        help="Path for clang executable",
    )
    parser.add_argument(
        "--clang_tidy",
        required=False,
        help="Path for clang-tidy executable",
    )
    parser.add_argument(
        "--env", action="append", default=[],
        help="Environment variable, as KEY=VALUE",
    )
    parser.add_argument(
        "--self_contained", action="store_true",
        help="Run CodeChecker with --self-contained",
    )
    parser.add_argument(
        "--trim_path_prefix", default="",
        help="Prefix removed from the stored source paths",
    )
    parser.add_argument(
        "--sources_dir", default="",
        help="Output directory receiving the copied source files",
    )

    args = parser.parse_args(argv)

    analyzer_plist_paths = []
    if args.analyzer_plists:
        analyzer_plist_paths = [
            item.split(",") for item in args.analyzer_plists.split(";")
        ]

    return Config(
        execution_mode=args.mode,
        severities=args.severities,
        codechecker_bin=os.path.realpath(args.codechecker or "/"),
        compile_commands=args.commands,
        codechecker_args=args.analyze,
        config_file=args.config,
        data_dir=args.data_dir,
        file_path=args.file,
        log_file=args.log,
        skip_file=args.skip,
        metadata_file=args.metadata,
        analyzer_plist_paths=analyzer_plist_paths,
        verbosity=args.verbosity,
        clang=os.path.realpath(args.clang or "/"),
        clang_tidy=os.path.realpath(args.clang_tidy or "/"),
        env=args.env,
        self_contained=args.self_contained,
        trim_path_prefix=args.trim_path_prefix,
        sources_dir=args.sources_dir,
    )


COMPILE_COMMANDS_ABSOLUTE_SUFFIX = ".abs"

EMPTY_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
                        "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>metadata</key>
    <dict>
        <key>generated_by</key>
        <dict>
            <key>name</key>
            <string>CodeChecker</string>
        </dict>
    </dict>
</dict>
</plist>
"""


def log(cfg: Config, msg: str) -> None:
    """
    Append message to the log file
    """
    with open(cfg.log_file, "a", encoding="utf-8") as log_file:
        log_file.write(msg)


def _compile_commands_absolute_path(cfg: Config) -> str:
    """Return the path for the absolute-paths version of
    compile_commands.json."""
    return cfg.compile_commands + COMPILE_COMMANDS_ABSOLUTE_SUFFIX


def _create_compile_commands_json_with_absolute_paths(cfg: Config):
    """
    Modifies the paths in compile_commands.json to contain the absolute path
    of the files.
    """
    absolute_path = _compile_commands_absolute_path(cfg)
    with open(
        cfg.compile_commands, "r", encoding="utf-8"
    ) as original_file, open(absolute_path, "w", encoding="utf-8") as new_file:
        content = original_file.read()
        # Replace "directory":"." with the absolute path
        # of the current working directory
        new_content = content.replace(
            '"directory":".', f'"directory":"{os.getcwd()}'
        )
        new_file.write(new_content)


def _run_codechecker(cfg: Config) -> None:
    """
    Runs CodeChecker analyze
    """
    absolute_path = _compile_commands_absolute_path(cfg)
    standalone_args: list[str] = []
    if cfg.self_contained:
        # Bazel sources are symlinks into the sandbox: keep them unresolved,
        # so they get copied as regular files to their sandbox-relative
        # location, with the sandbox prefix trimmed.
        standalone_args = [
            "--keep-symlink",
            "--self-contained",
            "--trim-path-prefix=" + cfg.trim_path_prefix,
        ]
    codechecker_cmd: list[str] = (
        [cfg.codechecker_bin, "analyze"]
        + cfg.codechecker_args.split()
        + standalone_args
        + ["--output=" + cfg.data_dir]
        + ["--file=*/" + cfg.file_path]
        + ["--skip", cfg.skip_file]
        + ["--config", cfg.config_file]
        + [absolute_path]
        + ["-j=1"]  # Analysis of a single file should use a single thread!
    )

    cc_env = build_env(cfg.env, cfg.log_file, cfg.clang, cfg.clang_tidy)
    env_prefix = " ".join(f"{key}={cc_env[key]}" for key in sorted(cc_env))
    log(cfg, f"CodeChecker command: {env_prefix} {' '.join(codechecker_cmd)}\n")
    log(cfg, "===---------------------------------------------===\n")
    log(cfg, "               CodeChecker error log               \n")
    log(cfg, "===---------------------------------------------===\n")

    result = subprocess.run(
        ["echo", "$PATH"],
        shell=True,
        # Env vars are set in bazel
        env=build_env(cfg.env, cfg.log_file, cfg.clang, cfg.clang_tidy),
        capture_output=True,
        text=True,
        check=False,
    )
    log(cfg, result.stdout)

    try:
        with open(cfg.log_file, "a", encoding="utf-8") as log_file:
            subprocess.run(
                codechecker_cmd,
                # Env vars are set in bazel
                env=build_env(cfg.env, cfg.log_file, cfg.clang, cfg.clang_tidy),
                stdout=log_file,
                stderr=log_file,
                check=True,
            )
    except subprocess.CalledProcessError as e:
        log(cfg, e.output.decode() if e.output else "")
        if e.returncode == 1 or e.returncode >= 128:
            fail(
                cfg.log_file,
                f"CodeChecker failed with return code {e.returncode}\n",
                e.returncode,
            )


def _relocate_plist_sources(cfg: Config, plist_path: str) -> None:
    """
    Point the entries of a moved plist file to the declared sources directory.

    CodeChecker (--self-contained) writes the 'files' entries relative to the
    temporary analysis output as 'sources/<path>'. The plist is moved to its
    final location, and the copied sources to the declared sources directory,
    so the entries are rewritten to be relative to the plist's new location.
    """
    prefix = SOURCES_DIR_NAME + os.sep
    with open(plist_path, "rb") as plist_file:
        content = plistlib.load(plist_file)

    plist_dir = os.path.dirname(os.path.abspath(plist_path))
    files = []
    for entry in content.get("files", []):
        if entry.startswith(prefix):
            entry = os.path.relpath(
                os.path.join(cfg.sources_dir, entry[len(prefix):]),
                plist_dir,
            )
        files.append(entry)
    content["files"] = files

    with open(plist_path, "wb") as plist_file:
        plistlib.dump(content, plist_file)


def _move_sources(cfg: Config) -> None:
    """
    Move the sources copied by CodeChecker to the declared output directory.
    The directory must always exist, even if nothing was copied.
    """
    os.makedirs(cfg.sources_dir, exist_ok=True)
    scratch_sources = os.path.join(cfg.data_dir, SOURCES_DIR_NAME)
    if os.path.isdir(scratch_sources):
        shutil.copytree(
            scratch_sources, cfg.sources_dir, dirs_exist_ok=True
        )
        shutil.rmtree(scratch_sources)


def _move_output_files(cfg: Config):
    """
    Move output files from the temporary directory to their final destination
    If a file doesn't exists, write an empty output file to the target.
    This can happen when an analysis was skipped due to a CodeChecker skipfile.
    For each analysis action we must have an output file, even if its skipped,
    so we substitute it with an empty one.
    """
    # NOTE: the following we do to get rid of md5 hash in plist file names
    # Copy the plist files to the specified destinations
    destination_and_source_pattern_pairs = [
        (analyzer[1], re.compile(rf"_{analyzer[0]}_.*\.plist$"))
        for analyzer in cfg.analyzer_plist_paths
    ]

    plist_exists: bool = False

    for (
        destination_plist_path,
        source_plist_search_pattern,
    ) in destination_and_source_pattern_pairs:
        for file_path in os.listdir(cfg.data_dir):
            if not os.path.isfile(os.path.join(cfg.data_dir, file_path)):
                continue
            if source_plist_search_pattern.search(file_path):
                shutil.move(
                    os.path.join(cfg.data_dir, file_path),
                    destination_plist_path,
                )
                plist_exists = True
                if cfg.self_contained:
                    _relocate_plist_sources(cfg, destination_plist_path)
                break
        else:
            with open(destination_plist_path, "w", encoding="utf-8") as file:
                file.write(EMPTY_PLIST)

    # A CodeChecker-compliant result directory for the entire analysis may
    # have any number of plist files, but exactly one metadata.json file,
    # as described in
    # https://github.com/Ericsson/codechecker/blob/master/docs/report_directory.md.
    # The problem is that in per-file mode, each translation unit is analyzed
    # as a standalone analysis, each will have its own result directory and
    # metadata.json file. To remain complaint, we will eventually merge all
    # metadata files into a single one, but for now, we create a unique
    # metadata file name before copying it over.

    if os.path.isfile(os.path.join(cfg.data_dir, "metadata.json")):
        shutil.move(
            os.path.join(cfg.data_dir, "metadata.json"),
            cfg.metadata_file,
        )
    elif plist_exists:
        raise RuntimeError(
            "[ERROR] metadata.json doesn't exist despite "
            "successful analysis."
        )
    # This happens when the file was skipped.
    # CodeChecker does not create metadata
    # if no analysis was performed.
    else:
        with open(cfg.metadata_file, "w", encoding="utf-8") as file:
            file.write("{}")


def main():
    """
    Main function of CodeChecker wrapper
    """
    cfg = parse_args()
    setup_logging(cfg.verbosity, cfg.log_file)
    if cfg.execution_mode == "Run":
        _create_compile_commands_json_with_absolute_paths(cfg)
        _run_codechecker(cfg)
        _move_output_files(cfg)
        if cfg.self_contained:
            _move_sources(cfg)
    elif cfg.execution_mode == "Parse":
        with open(cfg.log_file, "a", encoding="utf-8"):
            pass
        parse(
            input_dir=cfg.data_dir,
            codechecker=cfg.codechecker_bin,
            config=cfg.config_file,
            env="",
            log=cfg.log_file,
            clang=cfg.clang,
            clang_tidy=cfg.clang_tidy,
        )
    elif cfg.execution_mode == "Test":
        check_results(cfg.data_dir, cfg.log_file, cfg.severities)
    else:
        fail(
            cfg.log_file,
            f"Wrong codechecker script mode: {cfg.execution_mode}",
        )


if __name__ == "__main__":
    main()
