//! Reads CPU, memory and per-program memory and CPU use from /proc.
const cpu = @import("cpu.zig");
const memory = @import("memory.zig");
const process = @import("process.zig");

pub const CpuTimes = cpu.CpuTimes;
pub const CpuUsage = cpu.CpuUsage;
pub const getUsageByCpu = cpu.getUsageByCpu;
pub const getTotalCpuUsage = cpu.getTotalCpuUsage;
pub const getElapsedTicks = cpu.getElapsedTicks;
pub const Memory = memory.Memory;
pub const Program = process.Program;
pub const getPrograms = process.getPrograms;

// Tests only run in files referenced from a test block here.
test {
    _ = cpu;
    _ = memory;
    _ = process;
    _ = @import("utils.zig");
}
