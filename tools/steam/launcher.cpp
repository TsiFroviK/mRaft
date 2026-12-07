#include <limits.h>
#include <mach-o/dyld.h>
#include <unistd.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

// Entry point exported by the Unity 2021.3.45f2 macOS Mono player.
int PlayerMain(int argc, const char **argv);

int main(int argc, char **argv) {
    char executable[PATH_MAX];
    uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) != 0) {
        std::fputs("mRaft: executable path exceeds PATH_MAX\n", stderr);
        return EXIT_FAILURE;
    }
    char absolute[PATH_MAX];
    if (!realpath(executable, absolute)) {
        std::perror("mRaft: executable path");
        return EXIT_FAILURE;
    }
    std::vector<const char *> arguments(argv, argv + argc + 1);
    arguments[0] = absolute;
    char directory[PATH_MAX];
    std::strcpy(directory, absolute);
    *std::strrchr(directory, '/') = '\0';
    if (chdir(directory) != 0) {
        std::perror("mRaft: entering Contents/MacOS");
        return EXIT_FAILURE;
    }
    // Let the Metal player honor the game's frame limit above display refresh.
    // An explicit environment setting remains available for timing comparisons.
    if (setenv("UNITY_DISPLAYLINK_BLIT", "0", 0) != 0) {
        std::perror("mRaft: configuring presentation");
        return EXIT_FAILURE;
    }
    return PlayerMain(argc, arguments.data());
}
