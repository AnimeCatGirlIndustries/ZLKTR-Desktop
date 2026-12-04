//! The entry for every target: `std.Io` and the allocator from the process, the shell the
//! build chose for the target, the application's owner started, the shell run on this
//! thread until the person is done, the owner stopped (docs/spec/app.md).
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

    // A shell that is only being looked at has its window filled from what `init`
    // published, and nothing is started: no port is listened on.
    if (shell.inspect_only) return shell.run(application);
    var owner = try io.concurrent(app.App.run, .{application});
    const status = shell.run(application);
    owner.cancel(io) catch {};
    return status;
}
