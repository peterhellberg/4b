const std = @import("std");

pub const SCREEN_W = 16;
pub const SCREEN_H = 16;
pub const PROG_SIZE = 256;
pub const REG_COUNT = 16;
pub const FLAG_COUNT = 16;

pub const VM = extern struct {
    program: [PROG_SIZE]u16,
    regs: [REG_COUNT]u8,
    acc: u8,
    screen: [SCREEN_W * SCREEN_H]u8,
    flags: [FLAG_COUNT]u8,
    pc: u8,
    buttons: u8,
};

pub export fn fourb_vm_init(vm: *VM) void {
    @memset(&vm.program, 0);
    @memset(&vm.regs, 0);

    vm.acc = 0;

    @memset(&vm.screen, 0);
    @memset(&vm.flags, 0);

    vm.pc = 0;
    vm.buttons = 0;
}

fn coords(vm: *const VM, a: u4, b: u4) struct { x: usize, y: usize } {
    return .{ .x = vm.regs[a] & 0x0F, .y = vm.regs[b] & 0x0F };
}

pub export fn fourb_vm_tick(vm: *VM) void {
    const word = vm.program[vm.pc];
    const op: u4 = @intCast((word >> 8) & 0xF);
    const a: u4 = @intCast((word >> 4) & 0xF);
    const b: u4 = @intCast(word & 0xF);

    vm.pc +%= 1;

    switch (op) {
        0x0 => {},
        0x1 => vm.acc = vm.regs[a] & 0x0F,
        0x2 => vm.regs[a] = vm.acc & 0x0F,
        0x3 => vm.acc = a,
        0x4 => vm.acc = vm.buttons & 0x0F,
        // Local 4b extension: opcode 0x5 with a == 1 decrements.
        // All historical ROMs encode a == 0 here (plain inc).
        0x5 => {
            const step: u8 = if (a == 1) 15 else 1;

            vm.acc = (vm.acc + step) & 0x0F;
        },
        0x6 => @memset(&vm.screen, 0),
        0x7 => vm.acc = (vm.acc << 1) & 0x0F,
        0x8 => vm.acc >>= 1,
        0x9 => {
            const c = coords(vm, a, b);

            vm.acc = vm.screen[c.y * SCREEN_W + c.x];
        },
        0xA => {
            const c = coords(vm, a, b);
            const idx = c.y * SCREEN_W + c.x;

            vm.screen[idx] = if (vm.screen[idx] == 0) 1 else 0;
        },
        // flag stores its own address, so jmp re-executes the flag word
        // (a loop-to-flag, not a call/return).
        0xB => vm.flags[a] = vm.pc -% 1,
        0xC => vm.pc = vm.flags[a],
        0xD => {
            if (vm.regs[a] != vm.acc) vm.pc +%= 1;
        },
        0xE => {
            if (vm.regs[a] <= vm.acc) vm.pc +%= 1;
        },
        0xF => {
            if (vm.regs[a] >= vm.acc) vm.pc +%= 1;
        },
    }
}

pub export fn fourb_vm_load_rom(vm: *VM, rom: [*]const u8, len: usize) void {
    fourb_vm_init(vm);

    var i: usize = 0;

    while (i < PROG_SIZE and i * 12 / 8 < len) : (i += 1) {
        const base = i * 12;

        var word: u16 = 0;

        for (0..12) |k| {
            const g = base + k;

            if (g / 8 < len and (rom[g / 8] >> @intCast(g % 8)) & 1 != 0) {
                word |= @as(u16, 1) << @intCast(k);
            }
        }

        vm.program[i] = word;
    }
}

/// Build one 12-bit instruction word from its opcode and operand nibbles.
fn inst(op: u4, a: u4, b: u4) u16 {
    return (@as(u16, op) << 8) | (@as(u16, a) << 4) | b;
}

test "vm: data movement and alu" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.program[0] = inst(0x0, 0xF, 0xF);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(1, vm.pc);

    vm.program[1] = inst(0x3, 9, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(9, vm.acc);

    vm.program[2] = inst(0x2, 4, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(9, vm.regs[4]);

    vm.acc = 0;
    vm.program[3] = inst(0x1, 4, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(9, vm.acc);

    vm.buttons = 0b1010;
    vm.program[4] = inst(0x4, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0b1010, vm.acc);

    vm.acc = 15;
    vm.program[5] = inst(0x5, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.acc);

    vm.acc = 8;
    vm.program[6] = inst(0x7, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.acc);

    vm.acc = 15;
    vm.program[7] = inst(0x7, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(14, vm.acc);

    vm.acc = 1;
    vm.program[8] = inst(0x8, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.acc);

    vm.acc = 15;
    vm.program[9] = inst(0x8, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(7, vm.acc);
}

test "vm: dec wraps mod 16, inc ignores spare nibble" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    // dec (opcode 0x5, a == 1) from every value.
    var v: u8 = 0;

    while (v < 16) : (v += 1) {
        vm.acc = v;
        vm.program[0] = inst(0x5, 1, 0);
        vm.pc = 0;

        fourb_vm_tick(&vm);
        try std.testing.expectEqual(v -% 1 & 0x0F, vm.acc);
    }

    // inc (a == 0) still increments, with any b nibble.
    vm.acc = 15;
    vm.program[0] = inst(0x5, 0, 0xF);
    vm.pc = 0;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.acc);

    // Only a == 1 decrements; other spare nibbles still inc.
    vm.acc = 5;
    vm.program[0] = inst(0x5, 2, 0);
    vm.pc = 0;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(6, vm.acc);
}

test "vm: peek flip cls" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.regs[2] = 3;
    vm.regs[3] = 5;

    vm.program[0] = inst(0xA, 2, 3);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(1, vm.screen[5 * SCREEN_W + 3]);
    try std.testing.expectEqual(0, vm.screen[5 * SCREEN_W + 2]);

    vm.program[1] = inst(0x9, 2, 3);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(1, vm.acc);

    vm.program[2] = inst(0x6, 0, 0);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.screen[5 * SCREEN_W + 3]);
}

test "vm: flag records own position and jmp returns to it" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.program[13] = inst(0xB, 1, 0);
    vm.program[14] = inst(0xC, 1, 0);
    vm.pc = 13;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(13, vm.flags[1]);
    try std.testing.expectEqual(14, vm.pc);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(13, vm.pc);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(14, vm.pc);
    try std.testing.expectEqual(13, vm.flags[1]);
}

fn expectSkip(comptime op: u4, r: u4, acc: u4, executes_next: bool) !void {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.program[100] = inst(op, 9, 0);
    vm.program[101] = inst(0x3, 15, 0);
    vm.pc = 100;
    vm.acc = acc;
    vm.regs[9] = r;

    fourb_vm_tick(&vm);
    fourb_vm_tick(&vm);
    try std.testing.expectEqual(executes_next, vm.acc == 15);
}

test "vm: ifeq ifgt iflt conditional skip" {
    try expectSkip(0xD, 5, 5, true);
    try expectSkip(0xD, 4, 5, false);
    try expectSkip(0xD, 6, 5, false);
    try expectSkip(0xE, 6, 5, true);
    try expectSkip(0xE, 5, 5, false);
    try expectSkip(0xE, 4, 5, false);
    try expectSkip(0xF, 4, 5, true);
    try expectSkip(0xF, 5, 5, false);
    try expectSkip(0xF, 6, 5, false);
}

test "vm: pc wraps at 255" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.program[255] = inst(0xB, 2, 0);
    vm.pc = 255;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(255, vm.flags[2]);
    try std.testing.expectEqual(0, vm.pc);

    var vm2: VM = undefined;

    fourb_vm_init(&vm2);

    vm2.flags[3] = 255;
    vm2.program[0] = inst(0xC, 3, 0);
    vm2.program[255] = inst(0x5, 0, 0);

    fourb_vm_tick(&vm2);
    try std.testing.expectEqual(255, vm2.pc);
    fourb_vm_tick(&vm2);
    try std.testing.expectEqual(1, vm2.acc);
    try std.testing.expectEqual(0, vm2.pc);
}

test "vm: load rom unpacks lsb-first 12-bit words" {
    var vm: VM = undefined;

    vm.acc = 9;

    const rom = [_]u8{ 0x80, 0x03, 0x21 };

    fourb_vm_load_rom(&vm, &rom, rom.len);
    try std.testing.expectEqual(0x380, vm.program[0]);
    try std.testing.expectEqual(0x210, vm.program[1]);
    try std.testing.expectEqual(0, vm.program[2]);
    try std.testing.expectEqual(0, vm.acc);
    try std.testing.expectEqual(0, vm.pc);

    const truncated = [_]u8{ 0xFF, 0xFF };

    fourb_vm_load_rom(&vm, &truncated, truncated.len);
    try std.testing.expectEqual(0xFFF, vm.program[0]);
    try std.testing.expectEqual(0x00F, vm.program[1]);
    try std.testing.expectEqual(0, vm.program[2]);
}

test "vm: c abi layout matches 4b.c" {
    try std.testing.expectEqual(0, @offsetOf(VM, "program"));
    try std.testing.expectEqual(512, @offsetOf(VM, "regs"));
    try std.testing.expectEqual(528, @offsetOf(VM, "acc"));
    try std.testing.expectEqual(529, @offsetOf(VM, "screen"));
    try std.testing.expectEqual(785, @offsetOf(VM, "flags"));
    try std.testing.expectEqual(801, @offsetOf(VM, "pc"));
    try std.testing.expectEqual(802, @offsetOf(VM, "buttons"));
    try std.testing.expectEqual(804, @sizeOf(VM));
}

test "vm: conditional skip wraps past 255" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    // ifeq r9 with r9 != acc skips the word at 0, landing on 1.
    vm.program[255] = inst(0xD, 9, 0);
    vm.program[0] = inst(0x3, 7, 0);
    vm.pc = 255;
    vm.acc = 5;
    vm.regs[9] = 4;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(1, vm.pc);
}

test "vm: double flip toggles back" {
    var vm: VM = undefined;

    fourb_vm_init(&vm);

    vm.regs[0] = 1;
    vm.regs[1] = 1;
    vm.program[0] = inst(0xA, 0, 1);

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(1, vm.screen[1 * SCREEN_W + 1]);

    vm.pc = 0;

    fourb_vm_tick(&vm);
    try std.testing.expectEqual(0, vm.screen[1 * SCREEN_W + 1]);
}
