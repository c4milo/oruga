//! Tasks that answer when the test says so. The world counts the tasks that run.
const std = @import("std");

pub const Error = error{ Down, Stopped, Deadlock };
pub const tasks_max = 8;

pub const World = struct {
    tasks: [tasks_max]Task = @splat(.{}),

    /// The state of one task.
    const Task = struct {
        starts: u32 = 0,
        answered: bool = false,
        fails: bool = false,
        ended: bool = false,
        stopped: bool = false,

        pub fn runs(task: Task) bool {
            return task.starts > 0 and !task.ended;
        }
    };

    pub fn create(world: *World, index: usize) Create {
        return .{ .task = &world.tasks[index], .index = index };
    }

    pub fn running(world: *const World) usize {
        var count: usize = 0;
        for (world.tasks) |task| count += @intFromBool(task.runs());
        return count;
    }
};

/// Gives its index, or an error when the task fails. It must not be polled again after that.
const Create = struct {
    task: *World.Task,
    index: usize,
    started: bool = false,

    pub const WaitResult = Error!usize;
    pub const waits_for_promise = false;

    pub fn wait_poll(pending: *Create) ?WaitResult {
        const task = pending.task;
        std.debug.assert(!task.ended);
        if (!pending.started) task.starts += 1;
        pending.started = true;
        if (!task.answered) return null;
        task.ended = true;
        return if (task.fails) error.Down else pending.index;
    }

    pub fn wait_stop(pending: *Create) void {
        std.debug.assert(!pending.task.ended);
        pending.task.stopped = true;
    }
};
