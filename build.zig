const std = @import("std");

// Although this function looks imperative, note that its job is to
// declaratively construct a build graph that will be executed by an external
// runner.
pub fn build(b: *std.Build) void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_arch = .x86_64,
            .os_tag = .linux,
        },
    });

    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall });

    // We will also create a module for our other entry point, 'main.zig'.
    const exe_mod = b.createModule(.{
        // `root_source_file` is the Zig "entry point" of the module. If a module
        // only contains e.g. external object files, you can make this `null`.
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = true,
    });

    // This creates another `std.Build.Step.Compile`, but this one builds an executable
    // rather than a static library.
    const exe = b.addExecutable(.{
        .name = "neozig",
        .root_module = exe_mod,
    });

    // This declares intent for the executable to be installed into the
    // standard location when the user invokes the "install" step (the default
    // step when running `zig build`).
    b.installArtifact(exe);

    // This *creates* a Run step in the build graph, to be executed when another
    // step is evaluated that depends on it. The next line below will establish
    // such a dependency.
    const run_cmd = b.addRunArtifact(exe);

    // By making the run step depend on the install step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    // This is not necessary, however, if the application depends on other installed
    // files, this ensures they will be present and in the expected location.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    // This creates a build step. It will be visible in the `zig build --help` menu,
    // and can be selected like this: `zig build run`
    // This will evaluate the `run` step rather than the default, which is "install".
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Create a module for session tests
    const session_test_mod = b.createModule(.{
        .root_source_file = b.path("src/test_session.zig"),
        .target = target,
        .optimize = optimize,
        .strip = true,
    });

    // Add unit tests for the main module
    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    // Add session tests
    const session_tests = b.addTest(.{
        .root_module = session_test_mod,
    });

    const run_session_tests = b.addRunArtifact(session_tests);

    // Create a combined test step that runs all tests
    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_exe_unit_tests.step);
    test_step.dependOn(&run_session_tests.step);

    // Create a specific step for session tests
    const session_test_step = b.step("test-session", "Run session tests");
    session_test_step.dependOn(&run_session_tests.step);

    // Create a module for HTTP client
    const http_client_mod = b.createModule(.{
        .root_source_file = b.path("src/http_client.zig"),
        .target = target,
        .optimize = optimize,
        .strip = true,
    });

    // Create a module for HTTP client tests
    const test_http_client_mod = b.createModule(.{
        .root_source_file = b.path("src/test_http_client.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Create a module for TCP tests
    const test_tcp_mod = b.createModule(.{
        .root_source_file = b.path("src/test-tcp.zig"),
        .target = target,
        .optimize = optimize,
        .strip = true,
    });

    // Add HTTP client tests
    const http_client_tests = b.addTest(.{
        .root_module = test_http_client_mod,
    });

    const run_http_client_tests = b.addRunArtifact(http_client_tests);

    // Add to combined test step
    test_step.dependOn(&run_http_client_tests.step);

    // Create a specific step for HTTP client tests
    const http_client_test_step = b.step("test-http-client", "Run HTTP client tests");
    http_client_test_step.dependOn(&run_http_client_tests.step);

    // Add executable for HTTP client
    const http_client_exe = b.addExecutable(.{
        .name = "http_client",
        .root_module = http_client_mod,
    });

    // Install the HTTP client executable
    b.installArtifact(http_client_exe);

    // Add executable for HTTP client
    const test_tcp_exe = b.addExecutable(.{
        .name = "test-tcp",
        .root_module = test_tcp_mod,
    });

    // Install the HTTP client executable
    b.installArtifact(test_tcp_exe);

    // Add run step for HTTP client
    const run_http_client_cmd = b.addRunArtifact(http_client_exe);
    run_http_client_cmd.step.dependOn(b.getInstallStep());

    // Allow arguments to be passed to the HTTP client
    if (b.args) |args|
        run_http_client_cmd.addArgs(args);

    // Create a step for running the HTTP client
    const run_http_client_step = b.step("run-http-client", "Run the HTTP client");
    run_http_client_step.dependOn(&run_http_client_cmd.step);
}
