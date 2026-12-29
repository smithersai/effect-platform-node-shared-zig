//! Run a synchronous command on the caller's thread.
const fx = @import("effect");

/// Callbacks borrow the same context and see the final exit only for
/// the duration of the call. A custom teardown decides the return code.
pub fn Options(comptime Plan: type, comptime Context: type) type {
    if (Context != void and (@typeInfo(Context) != .pointer or @typeInfo(Context).pointer.size != .one))
        @compileError("pass a context pointer or {}");
    const Exit = fx.Exit(Plan.Value, Plan.Failure);
    return struct {
        policy: fx.HostOptions(Plan.Failure) = .{},
        report: *const fn (Context, *const Exit) void,
        teardown: ?*const fn (Context, *const Exit, u8) u8 = null,
    };
}

/// Run the borrowed plan once, then report any requested diagnostic
/// before teardown. Return the code to main without exiting or installing
/// signal handlers. Signals and panics may skip cleanup. Callbacks must
/// return normally for teardown to run. Keep all borrowed payloads alive
/// until runMain returns, including after the plan releases its resources.
pub fn runMain(
    plan: anytype,
    context: anytype,
    options: Options(@TypeOf(plan.*), @TypeOf(context)),
) u8 {
    const exit = plan.run();
    const status = exit.hostStatus(options.policy);
    if (status.report_error) options.report(context, &exit);
    if (options.teardown) |teardown| return teardown(context, &exit, status.code);
    return status.code;
}
