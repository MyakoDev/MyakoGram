"""Choose conservative concurrency from the runner's actual CPU and RAM."""

import os
import subprocess


def choose_resources(cpus, memory_bytes):
    cpus = max(1, cpus)
    memory_gib = memory_bytes / (1024 ** 3)
    jobs = min(3, max(1, cpus // 2), max(1, int((memory_gib - 2) // 4)))
    swift_jobs = max(1, min(2, cpus // jobs))
    return jobs, swift_jobs


if __name__ == "__main__":
    cpus = int(subprocess.check_output(["sysctl", "-n", "hw.logicalcpu"], text=True))
    memory_bytes = int(subprocess.check_output(["sysctl", "-n", "hw.memsize"], text=True))
    jobs, swift_jobs = choose_resources(cpus, memory_bytes)
    print(f"Runner: {cpus} logical CPUs, {memory_bytes / (1024 ** 3):.1f} GiB RAM")
    print(f"Bazel jobs: {jobs}; Swift driver jobs per action: {swift_jobs}")
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as output:
        output.write(f"BAZEL_JOBS={jobs}\nSWIFT_JOBS={swift_jobs}\n")
