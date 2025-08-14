const std = @import("std");

const BLV_L_OFFSET: u32 = 1966546385;

pub const CODER = struct {
    en_map: [256]u8,
    de_map: [256]u8,

    const en = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const de = "dhULNVGsuAk/MxH6ibjcEfRqDWYznXBe9Pl7+SKoZ8pJaICgrQO0mF21yv345wtT";

    pub fn init() @This() {
        var self = @This(){
            .en_map = [_]u8{0} ** 256,
            .de_map = [_]u8{0} ** 256,
        };

        self.zip(&self.en_map, en, de);
        self.zip(&self.de_map, de, en);
        return self;
    }

    // 创建字符映射表
    // 填充映射表，将a中的字节映射到b中的对应字节
    pub fn zip(self: @This(), tomap: *[256]u8, a: []const u8, b: []const u8) void {
        _ = self;
        std.debug.assert(a.len == b.len);
        for (a, 0..) |a_byte, i| {
            tomap[a_byte] = b[i];
        }
    }

    pub fn base64decode(self: @This(), allocator: std.mem.Allocator, data: []const u8) ![]u8 {
        const mapped = try allocator.alloc(u8, data.len);
        defer allocator.free(mapped);
        // std.debug.print("before stand base64 decode map:{x}\ndata:{x}\n", .{self.de_map, data});
        // 应用解码映射
        for (mapped, 0..) |*byte, i| {
            const x = self.de_map[data[i]];
            // std.debug.print("{},", .{x});
            if (x != 0) {
                byte.* = x;
            } else {
                byte.* = data[i];
            }
        }
        // std.debug.print("before stand base64 decode:{x}\n", .{mapped});
        const decoder = std.base64.standard.Decoder;
        const len = try decoder.calcSizeForSlice(mapped);

        const decoded = try allocator.alloc(u8, len);
        try decoder.decode(decoded, mapped);
        return decoded;
    }

    pub fn base64encode(self: @This(), allocator: std.mem.Allocator, rawdata: []const u8) ![]u8 {
        const encoded_len = std.base64.standard.Encoder.calcSize(rawdata.len);
        const encoded = try allocator.alloc(u8, encoded_len);
        defer allocator.free(encoded);

        _ = std.base64.standard.Encoder.encode(encoded, rawdata);

        // 应用字符映射
        const mapped = try allocator.alloc(u8, encoded.len);
        // 应用编码映射
        for (mapped, 0..) |*byte, i| {
            const x = self.en_map[encoded[i]];
            if (x != 0) {
                byte.* = x;
            } else {
                byte.* = encoded[i];
            }
        }

        return mapped;
    }

    pub fn blv_decode(self: @This(), allocator: std.mem.Allocator, data: []const u8) !std.AutoHashMap(u8, []u8) {
        _ = self;

        var info = std.AutoHashMap(u8, []u8).init(allocator);
        var in = std.io.fixedBufferStream(data);
        var reader = in.reader();

        while (in.pos < data.len) {
            // 读取键（1字节）
            const key = try reader.readByte();
            // 读取长度（4字节，大端序）
            const encoded_length = try reader.readInt(u32, .big);

            // 解码长度（减去特定常量）
            const length = encoded_length - BLV_L_OFFSET;
            // 确保剩余数据足够
            if (in.pos + length > data.len) return error.InvalidBLVLength;

            // 提取值（复制数据，避免引用外部缓冲区）
            const value = try allocator.dupe(u8, data[in.pos .. in.pos + length]);
            in.pos += length;

            // 存储到映射中
            try info.put(key, value);
        }

        return info;
    }

    fn randbyte(allocator: std.mem.Allocator) ![]u8 {
        var prng = std.Random.DefaultPrng.init(@as(u64, @intCast(std.time.milliTimestamp())));
        const random = prng.random();

        const min = 5;
        const max = 20;
        const length = random.intRangeAtMost(usize, min, max);

        const data = try allocator.alloc(u8, length);
        random.bytes(data);
        return data;
    }
    // BLV编码函数
    pub fn blv_encode(self: @This(), allocator: std.mem.Allocator, info: std.AutoHashMap(u8, []const u8)) ![]u8 {
        _ = self;

        // 创建缓冲区
        var data = std.ArrayList(u8).init(allocator);
        errdefer data.deinit();

        // 添加随机字节到map
        var info_copy = try info.clone();
        defer info_copy.deinit();

        const rand1 = try randbyte(allocator);
        defer allocator.free(rand1);
        try info_copy.put(0, rand1);

        const rand2 = try randbyte(allocator);
        defer allocator.free(rand2);
        try info_copy.put(39, rand2);

        // 遍历map并写入数据
        var it = info_copy.iterator();
        while (it.next()) |entry| {
            const b = entry.key_ptr.*;
            const v = entry.value_ptr.*;

            // 写入键（1字节）
            try data.append(@intCast(b));

            // 写入长度（4字节，大端序）
            const length = @as(i32, @intCast(v.len));
            const encoded_length = length + BLV_L_OFFSET;
            try data.writer().writeInt(i32, encoded_length, .big);

            // 写入值
            try data.appendSlice(v);
        }

        return data.toOwnedSlice();
    }
};

// 测试函数
test "blv_encode test" {
    const allocator = std.testing.allocator;
    const coder = CODER.init();

    // 创建测试数据
    var info = std.AutoHashMap(i32, []const u8).init(allocator);
    defer info.deinit();

    try info.put(1, "value1");
    try info.put(2, "value2");

    // 执行编码
    const encoded = try coder.blv_encode(allocator, info);
    defer allocator.free(encoded);

    // 简单验证
    try std.testing.expect(encoded.len > 0);
    // std.debug.print("Encoded length: {}\n", .{encoded.len});
}
test "Base64 encode and decode round trip" {
    const allocator = std.testing.allocator;
    const coder = CODER.init();

    const original = "Hello, World! This is a test of the custom Base64 implementation.";
    const encoded = try coder.base64encode(allocator, original);
    defer allocator.free(encoded);

    const decoded = try coder.base64decode(allocator, encoded);
    defer allocator.free(decoded);

    try std.testing.expectEqualStrings(original, decoded);
}

test "BLV encode and decode round trip" {
    const allocator = std.testing.allocator;
    const coder = CODER.init();

    // 创建测试数据
    var original = std.AutoHashMap(i32, []const u8).init(allocator);
    defer {
        original.deinit();
    }

    try original.put(1, "value1");
    try original.put(2, "value2");
    try original.put(3, "longer value here");

    // 编码
    const encoded = try coder.blv_encode(allocator, original);
    defer allocator.free(encoded);

    // 解码
    var decoded = try coder.blv_decode(allocator, encoded);
    defer {
        var it = decoded.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.value_ptr.*);
        }
        decoded.deinit();
    }

    // 验证解码后的数据（忽略随机字段0和39）
    try std.testing.expectEqualStrings("value1", decoded.get(1).?);
    try std.testing.expectEqualStrings("value2", decoded.get(2).?);
    try std.testing.expectEqualStrings("longer value here", decoded.get(3).?);

    // 验证随机字段存在
    try std.testing.expect(decoded.contains(0));
    try std.testing.expect(decoded.contains(39));
    try std.testing.expect(decoded.contains(39));
}

test "Character mapping" {
    const coder = CODER.init();

    // 验证编码映射
    // try std.testing.expectEqual(coder.en[0], 'A');
    try std.testing.expectEqual(coder.en_map['A'], 'd'); // 第一个字符映射

    // 验证解码映射
    // try std.testing.expectEqual(coder.de[0], 'd');
    try std.testing.expectEqual(coder.de_map['d'], 'A'); // 第一个字符反向映射
}

test "blv decode" {
    const coder = CODER.init();
    const allocator = std.testing.allocator;
    // const data = "dsE1sXYSkLvEldAFxQ1DimwHc+fLfdxFxQ1PBG+OBVhGfqAjXVxlHV81biWFxQ1YMcu1/7dCMUyQh1E1sXEyML9rA1E1sXFmgKUZ7yQL+QmhehZ=";
    const data = "dsE1sXYwr9U0wrAFxQ1DimwHc+fLfdxFxQ1PYN8mnSSvHLSbEVxpW1xCD9WFxQ1YMcu1/7dCMUyQh1E1sXEyML+rA1E1sX1kyrTvktWYb/c12L+=";
    // const data = "dsE1sBfnOu5uZJhq9sEegFeUgIKyyduzmrAFxQ1DimwHc+fLfdxFxQ1PRoVMb7dgk1SEb2m0X7x6fdWFxQ1YMcu1/7dCMUyQh1E1sXEyML+rA1E1sXg2yEqSv/oxOEGK";
    const base64out = try coder.base64decode(allocator, data);
    defer allocator.free(base64out);

    var out = try coder.blv_decode(allocator, base64out);
    defer {
        var it = out.iterator();
        while (it.next()) |entry| {
            // std.debug.print("{}:{s}\n", .{ entry.key_ptr.*, entry.value_ptr.* });
            allocator.free(entry.value_ptr.*);
        }
        out.deinit();
    }

    const cmd = out.get(2).?;
    try std.testing.expectEqualStrings("CONNECT", cmd);
}
