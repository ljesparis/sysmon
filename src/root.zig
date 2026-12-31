//! Reads CPU, load average, memory and per-program memory and CPU use from /proc, and the
//! CPU temperature from /sys.
const cpu = @import("cpu.zig");
const loadavg = @import("loadavg.zig");
const memory = @import("memory.zig");
const process = @import("process.zig");
const process_read = @import("process_read.zig");
const program_group = @import("program_group.zig");
const temperature = @import("temperature.zig");
const users = @import("users.zig");

pub const CpuTimes = cpu.CpuTimes;
pub const CpuUsage = cpu.CpuUsage;
pub const getUsageByCpu = cpu.getUsageByCpu;
pub const getTotalCpuUsage = cpu.getTotalCpuUsage;
pub const getElapsedTicks = cpu.getElapsedTicks;
pub const readLoadavg = loadavg.read;
pub const Memory = memory.Memory;
pub const Program = process.Program;
pub const getPrograms = process.getPrograms;
pub const TemperatureSensor = temperature.Sensor;
pub const Users = users.Users;

// Tests only run in files referenced from a test block here.
test {
    _ = cpu;
    _ = loadavg;
    _ = memory;
    _ = process;
    _ = process_read;
    _ = program_group;
    _ = temperature;
    _ = users;
    _ = @import("utils.zig");
}
