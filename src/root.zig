//! Reads CPU, memory and per-program memory use from /proc.
const cpu = @import("cpu.zig");
const memory = @import("memory.zig");
const process = @import("process.zig");

pub const CpuTimes = cpu.CpuTimes;
pub const Memory = memory.Memory;
pub const Program = process.Program;
pub const getTopPrograms = process.getTopPrograms;
pub const TOP_COUNT = process.TOP_COUNT;

// Tests only run in files referenced from a test block here.
test {
    _ = cpu;
    _ = memory;
    _ = process;
    _ = @import("utils.zig");
}
