//! The entry of the program Zig makes whole, `zlktr`: `std.Io` and the allocator from the
//! process, the headless shell, the application's owner started, the shell run on this
//! thread until the person is done, the owner stopped (docs/contracts/application.md). The macOS
//! program's entry is Swift's (platforms/macos).
const std = @import("std");
const Io = std.Io;
const app = @import("app");
const Shell = @import("shell");

pub fn main(process: std.process.Init) !u8 {
    const io = process.io;
    var log_buffer: [1024]u8 = undefined;
    var log_file: Io.File.Writer = .init(.stderr(), io, &log_buffer);
    var log: app.net.Log = .{ .io = io, .writer = &log_file.interface };

    var shell: Shell = undefined;
    shell.init(process) catch |e| {
        log.print("zlktr: {s}\n", .{Shell.explain(e)}) catch {};
        return 2;
    };
    defer shell.deinit();

    const application = try process.gpa.create(app.App);
    defer process.gpa.destroy(application);
    application.init(io, process.gpa, shell.host(), .{ .trace = &log });

    var owner = try io.concurrent(app.App.run, .{application});
    const status = shell.run(application);
    if (application.end(&owner, app.App.stop_most)) |what| {
        log.print("zlktr: ended without waiting longer for {s}\n", .{what}) catch {};
        // the task that waits still uses all of this: nothing is let go but by the
        // process's end
        std.process.exit(1);
    }
    return status;
}
