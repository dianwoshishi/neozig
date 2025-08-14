const std = @import("std");
const crypto = std.crypto;
const http = std.http;
const net = std.net;
const os = std.os;
const time = std.time;

const DATA: u8 = 1;
const CMD: u8 = 2;
const MARK: u8 = 3;
const STATUS: u8 = 4;
const ERROR: u8 = 5;
const IP: u8 = 6;
const PORT: u8 = 7;
const REDIRECTURL: u8 = 8;
const FORCEREDIRECT: u8 = 9;


const BLV_L_OFFSET: u32 = 1966546385; // 原代码未定义，这里设为0
const READBUF = 4096;
const MAXREADSIZE = 1024 * 1024;
const HTTPCODE = 200;
const USE_REQUEST_TEMPLATE = 0; // 原代码未定义，这里设为0
const START_INDEX = 0; // 原代码未定义，这里设为0
const END_INDEX = 0; // 原代码未定义，这里设为0

const en = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const de = "dhULNVGsuAk/MxH6ibjcEfRqDWYznXBe9Pl7+SKoZ8pJaICgrQO0mF21yv345wtT"; // 原代码中这行有问题，可能需要正确的字符映射

var en_map: [256]u8 = .{0} ** 256;
var de_map: [256]u8 = .{0} ** 256;

const neoreg_hello = "6UNI/jhLR7X7fqPmY+m0BofOMNXNbVV2XNbiEVEODRxUbshHWKXC/mQWx0SNYVDFx1bKY0VDjcS3RcS/nGIOzVA0XOdI/cy=";

const SessionMap = std.StringHashMap(*Session);

var lock:std.Thread.Mutex = undefined;

// 定义命令类型枚举
const Command = enum {
    CONNECT,    // 建立连接
    FORWARD,    // 转发数据
    READ,       // 读取数据
    DISCONNECT, // 断开连接
    UNKNOWN,    // 未知命令

    // 从字符串解析命令枚举
    fn fromSlice(str: []const u8) Command {
        if (std.mem.eql(u8, str, "CONNECT")) return .CONNECT;
        if (std.mem.eql(u8, str, "FORWARD")) return .FORWARD;
        if (std.mem.eql(u8, str, "READ")) return .READ;
        if (std.mem.eql(u8, str, "DISCONNECT")) return .DISCONNECT;
        return .UNKNOWN;
    }
};


var sessions: SessionMap = undefined;

// 创建字符映射表
fn zip(comptime MapType: type, tomap: MapType, a: []const u8, b: []const u8) void {
    const size = @min(a.len, b.len);
    for (0..size) |i| {
        tomap.*[a[i]] = b[i];
    }
}


pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();
    // 修改后代码
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    const args = try std.process.argsAlloc(arena_allocator);
    if (args.len != 2) {
        std.log.err("Usage: {s} <listen_addr>", .{args[0]});
        return;
    }

    zip(@TypeOf(&en_map), &en_map, en, de);
    zip(@TypeOf(&de_map), &de_map, de, en);

    // std.debug.print("{x}", .{en_map});
    // std.debug.print("{x}", .{de_map});

    lock = std.Thread.Mutex{};

    // 解析监听地址
    const listen_addr_str = args[1];
    var listen_addr: net.Address = undefined;
    if (!std.mem.containsAtLeast(u8, listen_addr_str, 1, ":")) {
        listen_addr = try net.Address.parseIp("0.0.0.0", try std.fmt.parseInt(u16, listen_addr_str, 10));
    }else {
        listen_addr = try net.Address.parseIp("127.0.0.1", try std.fmt.parseInt(u16, listen_addr_str, 10));
    }

    // 初始化会话映射
    sessions = SessionMap.init(allocator);
    defer sessions.deinit();

    // 绑定地址和端口
    var listener = try listen_addr.listen(.{ .reuse_address = true });
    std.log.info("Server listening on http://127.0.0.1:8080", .{});


    // var server = try listen_addr.listen(.{.reuse_address = true});
    std.log.info("Listening on {s}", .{listen_addr_str});
    // 处理HTTP请求
    while (true) {
        var conn = try listener.accept();
        _ = try std.Thread.spawn(.{}, handleConnection, .{&conn});
    }
}

fn read(requests: *std.http.Server.Request) ![]u8 {

    // std.log.info("{}", .{requests});

    // reading the request body. create a reader and then
    // use the readAll function to read the request body into request_buf
    const reader = try requests.*.reader();
    var request_buf: [4096]u8 = undefined;
    const n = try reader.readAll(&request_buf);

    return request_buf[0..n];
}

fn write(requests: *std.http.Server.Request, content: []u8) !usize {
    // 准备响应缓冲区
    var resp_buf: [1024]u8 = undefined;

    // 创建流式响应，设置状态码为400 Bad Request
    var resp_streamer = requests.respondStreaming(.{
        .respond_options = .{ .status = .ok },
        .send_buffer = &resp_buf,
    });

    // 获取写入器
    var writer = resp_streamer.writer();

    // 写入内容
    const written = try writer.write(content);

    // 结束流式响应（必须调用以完成响应）
    try resp_streamer.end();

    return written;
}

// 处理单个HTTP连接的所有请求
fn handleConnection(conn: *std.net.Server.Connection) !void {
    defer conn.stream.close();

    // 为HTTP解析分配缓冲区
    var read_buffer: [8192]u8 = undefined;
    var http_server = std.http.Server.init(conn.*, &read_buffer);

    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();

    // 循环处理同一连接上的多个请求
    // while (true) {
        // 接收并解析HTTP请求头
        var requests = http_server.receiveHead() catch |err| {
            // 处理连接关闭或解析错误
            if (err == error.EndOfStream) return; // 客户端主动关闭连接
            std.log.err("Failed to receive request: {}", .{err});
            return ;
        };
        const body = try read(&requests);
        const n = body.len;

        if (n == 0){
            const out = try base64decode(allocator, neoreg_hello);
            std.log.debug("sending {s}\n", .{out});
            defer allocator.free(out);
            _ = try write(&requests, out);

        }else{
            std.log.debug("recieved {} bytes {s}\n", .{n, body});
            const out = try base64decode(allocator, body);
            defer allocator.free(out);
            std.debug.print("sending {x}\n", .{out});

            var info = try blv_decode(allocator, out);
            defer info.deinit();

            // 解析命令（从字段中提取并转换为枚举）
            const cmd_str = info.get(try std.fmt.allocPrint(allocator, "{d}", .{CMD}) );
            const cmd = Command.fromSlice(cmd_str.?);
            const mark = info.get(try std.fmt.allocPrint(allocator, "{d}", .{MARK}) );
            var rinfo = std.ArrayListUnmanaged([]const u8){};
            // 使用 switch 处理枚举命令（替代字符串比较）
            switch (cmd) {
                .CONNECT => {
                    const ip = info.get(try std.fmt.allocPrint(allocator, "{d}", .{IP}));
                    const port_str = info.get(try std.fmt.allocPrint(allocator, "{d}", .{PORT}));
                    const port = try std.fmt.parseInt(u16, port_str.?, 10);
                    // const port = try std.fmt.parseInt(u16, "9000", 10);

                    // 解析目标地址并建立连接
                    const address = try net.Address.parseIp(ip.?, port);
                    const re_conn = try net.tcpConnectToAddress(address);

                    // 存储会话
                    lock.lock();
                    defer lock.unlock();
                    var session = try Session.init(allocator, re_conn);
                    try sessions.put(mark.?, &session);

                    try rinfo.append(allocator, "OK");
                },

                .FORWARD => {
                    // 查找会话并转发数据
                    lock.lock();
                    const session = sessions.get(mark.?);
                    lock.unlock();

                    if (session) |sess| {
                        const data = info.get(try std.fmt.allocPrint(allocator, "{d}", .{DATA}));
                        if (sess.write(data.?)) {
                            try rinfo.append(allocator, "OK");
                        } else |err| {
                            try rinfo.append(allocator, "FAIL");
                            try rinfo.append(allocator, std.fmt.allocPrint(allocator, "{!}", .{err}) catch "unknown error");
                        }
                    } else {
                        try rinfo.append(allocator, "FAIL");
                        try rinfo.append(allocator, "session is closed");
                    }
                },

                .READ => {
                    // 读取会话缓冲区数据
                    lock.lock();
                    const session = sessions.get(mark.?);
                    lock.unlock();

                    if (session) |sess| {
                        try rinfo.append(allocator, "OK");
                        sess.mutex.lock();
                        defer sess.mutex.unlock();

                        if (sess.buf.items.len > 0) {
                            try rinfo.append(allocator, sess.buf.items);
                            sess.buf.clearRetainingCapacity();
                        }
                    } else {
                        try rinfo.append(allocator, "FAIL");
                        try rinfo.append(allocator, "session is closed");
                    }
                },

                .DISCONNECT => {
                    // 断开会话并清理
                    lock.lock();
                    defer lock.unlock();

                    if (sessions.fetchRemove(mark.?)) |entry| {
                        entry.value.deinit();
                    }
                    try rinfo.append(allocator, "OK");
                },

                .UNKNOWN => {
                    const out_unknown = try base64decode(allocator, neoreg_hello);
                    // std.log.debug("sending {s}", .{out});
                    defer allocator.free(out_unknown);
                    _ = try write(&requests, out_unknown);
                }
            }

            defer rinfo.deinit(allocator);


        }
    // }
}

test "base64decode" {
    // 初始化映射表
    for (en, 0..) |c, i| {
        en_map[c] = de[i];
    }
    for (de, 0..) |c, i| {
        de_map[c] = en[i];
    }
    const allocator = std.testing.allocator;
    const out = try base64decode(allocator, neoreg_hello);
    // std.debug.print("sending {s}", .{out});
    defer allocator.free(out);

    // std.debug.print("{s}", .{out});
    _ = try std.testing.expect(std.mem.indexOfNone(u8, out, "<!-- ") != null);


}

test "real" {
    // 初始化映射表
    for (en, 0..) |c, i| {
        en_map[c] = de[i];
    }
    for (de, 0..) |c, i| {
        de_map[c] = en[i];
    }
    const allocator = std.testing.allocator;
    // const data = try allocator.dupe(u8, "dsE1sXDIvpnT99AFxQ1DimwHc+fLfdxFxQ1PxGFjnl50W+WbifxNHNSRniWFxQ1YMcu1/7dCMUyQh1E1sXEvMLdrA1E1sX2MnV6fmnclnPzkxXm=");
    const data = try allocator.dupe(u8, "dsE1sXaPRy7V9sP2L7VtdoE1sXPLcmvHbExEd1E1sBVVY1AFDRVFWfu2fmumBE8mhoE1sXZQM7nCMUyr/7NsXcnXFc+rMLdoXcnX1Prai5Cm/4teUO8XfJZ=");
    defer allocator.free(data);
    const out = try base64decode(allocator, data);
    defer allocator.free(out);
    std.debug.print("sending {x}", .{out});


    var info = try blv_decode(allocator, out);
    defer info.deinit();


}

// test "base64_convert" {
//     // 初始化映射表
//     for (en, 0..) |c, i| {
//         en_map[c] = de[i];
//     }
//     for (de, 0..) |c, i| {
//         de_map[c] = en[i];
//     }
//     const allocator = std.testing.allocator;
//     var out = try allocator.dupe(u8, neoreg_hello);
//     defer allocator.free(out);
//     std.log.info("{s}", .{ neoreg_hello});
//     for (neoreg_hello, 0..) |c, i| {
//         const n = de_map[c];
//         if (n == 0) {
//             out[i] = c;
//         } else {
//             out[i] = n;
//         }
//     }
//     const x = try allocator.dupe(u8,"PCEtLSBBWFdYcVc1V1RsQnJkeFllRjhTMW1IQWpvUnNBOTRUYzNYTXloS2xkSisvQUpVdnlmZ2d4aDJsak5zcUJwNWVYcHJteHJLdWhweTcvYkhVQndZQ1AgLS0+");
//     defer allocator.free(x);
//     _ = try std.testing.expect(std.mem.eql(u8,out, x));
// }

fn base64decode(allocator: std.mem.Allocator ,data: []const u8) ![]u8 {
    lock.lock();
    defer lock.unlock();
    // std.debug.print("1 {s}\n", .{data});
    // var out = try allocator.dupe(u8, data);
    // defer allocator.free(out);
    // std.debug.print("2 {x}\n", .{de_map});
    // // std.log.info("{s}", .{data});
    //
    // for (data, 0..) |c, i| {
    //     const n = de_map[c];
    //     if (n == 0) {
    //         out[i] = c;
    //     } else {
    //         out[i] = n;
    //     }
    // }
    // std.debug.print("3", .{});
    // std.debug.print("{x}\n", .{ out});
        // 应用字符映射
    var mapped = try allocator.alloc(u8, data.len);
    defer allocator.free(mapped);

    for (0..data.len) |i| {
        const n = de_map[data[i]];
        mapped[i] = if (n == 0) data[i] else n;
    }

    const decoder = std.base64.standard.Decoder;
    const len = try decoder.calcSizeForSlice(mapped);
    // std.log.info("{},{s}", .{len, out});

    const decoded = try allocator.alloc(u8, len);
    try std.base64.standard.Decoder.decode(decoded, mapped);
    return decoded;
}

fn base64encode(allocator: std.mem.Allocator ,rawdata: []const u8) ![]u8 {
    const encoded = try allocator.alloc(u8, std.base64.standard.Encoder.calcSize(rawdata.len));
    _ = std.base64.standard.Encoder.encode(encoded, rawdata);

    // 应用字符映射
    var mapped = try allocator.alloc(u8, encoded.len);
    for (0..encoded.len) |i| {
        const n = en_map[encoded[i]];
        mapped[i] = if (n == 0) encoded[i] else n;
    }

    return mapped;
}

fn blv_decode(allocator: std.mem.Allocator ,data: [] u8) !std.StringHashMap([]u8) {
    lock.lock();
    defer lock.unlock();
    var info = std.StringHashMap([]u8).init(allocator);
    // std.log.info("{x}", .{data});
    var in = std.io.fixedBufferStream(data);
    var reader = in.reader();

    while (in.pos < data.len) {
        // 读取键（1字节）
        const key = try reader.readByte();
        // std.log.info("key, {}", .{key});
        // 读取长度（4字节，大端序）
        const encoded_length = try reader.readInt(u32, .big);

        // 解码长度（减去特定常量）
        const length = encoded_length - BLV_L_OFFSET;
        // std.debug.print("len, {}", .{length});
        // // 确保剩余数据足够
        if (in.pos + length > data.len) return error.InvalidBLVLength;

        // 提取值（使用切片引用，避免复制）
        const value = data[in.pos..in.pos+length];
        in.pos += length;
        std.debug.print("value: {s}\n", .{value});
        // 存储到映射中
        const str_key = try std.fmt.allocPrint(allocator, "{d}", .{key});
        defer allocator.free(str_key);
        try info.put(str_key, value);
    }

    return info;
}

fn randbyte(allocator: std.mem.Allocator) ![]u8 {
    var prng = std.rand.DefaultPrng.init(@as(u64, @intCast(std.time.milliTimestamp())));
    const random = prng.random();

    const min = 5;
    const max = 20;
    const length = random.intRangeAtMost(usize, min, max);

    const data = try allocator.alloc(u8, length);
    random.bytes(data);
    return data;
}

fn blv_encode(allocator: std.mem.Allocator ,info: std.StringHashMap([]u8)) ![]u8 {
    var data = std.ArrayList(u8).init(allocator);
    defer data.deinit();

    // 添加随机字节
    const rand1 = try randbyte();
    defer allocator.free(rand1);
    const rand2 = try randbyte();
    defer allocator.free(rand2);

    try data.append(0);
    try data.appendSlice(std.mem.toBytes(@as(i32, @intCast(rand1.len)) + BLV_L_OFFSET));
    try data.appendSlice(rand1);

    try data.append(39);
    try data.appendSlice(std.mem.toBytes(@as(i32, @intCast(rand2.len)) + BLV_L_OFFSET));
    try data.appendSlice(rand2);

    // 添加其他键值对
    var it = info.iterator();
    while (it.next()) |entry| {
        const b = try std.fmt.parseInt(u8, entry.key_ptr.*, 10);
        const v = entry.value_ptr.*;

        try data.append(b);
        try data.appendSlice(std.mem.toBytes(@as(i32, @intCast(v.len)) + BLV_L_OFFSET));
        try data.appendSlice(v);
    }

    return data.toOwnedSlice();
}

const Session = struct {
    conn: net.Stream, // 修改为TcpSocket
    buf: std.ArrayList(u8),
    input: std.ArrayList([]u8),
    closed: bool = false,
    allocator: std.mem.Allocator,
    mutex: std.Thread.Mutex,

    fn init(allocator: std.mem.Allocator, conn: net.Stream) !Session { // 修改为TcpSocket
        return .{
            .conn = conn,
            .buf = std.ArrayList(u8).init(allocator),
            .input = std.ArrayList([]u8).init(allocator),
            .allocator = allocator,
            .mutex = std.Thread.Mutex{},
        };
    }

    fn deinit(self: *Session) void {
        self.closed = true;
        self.conn.close(); // 关闭TcpSocket
        self.buf.deinit();

        // 清空输入队列
        self.input.deinit();
    }

    fn write(self: *Session, buf: [] u8) !void {
        if (self.closed) {
            return error.ConnClosed;
        }

        try self.input.append(buf);

        // 这里应该有一个goroutine处理发送，Zig中需要使用线程
        _ = try std.Thread.spawn(.{}, sendRoutine, .{self});
    }

    fn sendRoutine(self: *Session) !void {
        while (true) {
            if (self.closed) {
                return;
            }

            const node = self.input.items[0];
            defer _ = self.input.orderedRemove(0);
            // defer {
            //     self.allocator.destroy(node);
            // }

            _ = try self.conn.write(node);
        }
    }
};

fn newSession(allocator: std.mem.Allocator ,conn: net.StreamConn) !*Session {
    const sess = try allocator.create(Session);
    sess.* = Session.init(allocator, conn);

    // 启动读取协程
    _ = try std.Thread.spawn(.{}, readRoutine, .{sess});

    return sess;
}

fn readRoutine(sess: *Session) void {
    defer {
        // 清理资源
        sess.mutex.lock();
        defer sess.mutex.unlock();
        _ = sessions.remove(std.fmt.allocPrint(sess.allocator, "{*}", .{sess}) catch "");
        sess.deinit();
        sess.allocator.destroy(sess);
    }

    var buf: [READBUF]u8 = undefined;
    while (true) {
        if (sess.closed.load(.SeqCst)) {
            return;
        }

        const n = sess.conn.read(&buf) catch |err| {
            std.log.err("Read error: {}", .{err});
            return;
        };

        if (n == 0) {
            // 连接关闭
            return;
        }

        // 等待缓冲区有空间
        while (sess.buf.items.len > MAXREADSIZE) {
            time.sleep(10 * time.millisecond);
        }

        try sess.buf.appendSlice(buf[0..n]);
    }
}
//
// fn neoreg(allocator: std.mem.Allocator ,response: *http.Server.Response) !void {
//     // 修改后代码
//     response.status = @enumFromInt(HTTPCODE);
//
//     defer {
//         if (response.request.body) |body| {
//             body.close();
//         }
//     }
//
//     var data: []const u8 = &.{};
//     if (response.request.body) |body| {
//         data = try body.reader().readAllAlloc(allocator, 1024 * 1024);
//         defer allocator.free(data);
//     }
//
//     if (USE_REQUEST_TEMPLATE == 1 and data.len > 0) {
//         if (data.len > START_INDEX) {
//             data = data[START_INDEX..];
//         }
//         if (data.len > END_INDEX) {
//             data = data[0..data.len - END_INDEX];
//         }
//     }
//
//     var out: []u8 = undefined;
//     var out_defer = false;
//     if (data.len > 0) {
//         out = try base64decode(data);
//         out_defer = true;
//         defer {
//             if (out_defer) {
//                 allocator.free(out);
//             }
//         }
//     }
//
//     if (out.len > 0) {
//         var info = try blv_decode(out);
//         defer {
//             var it = info.iterator();
//             while (it.next()) |entry| {
//                 allocator.free(entry.value_ptr.*);
//             }
//             info.deinit();
//         }
//
//         var rinfo = std.StringHashMap([]u8).init(allocator);
//         defer {
//             var it = rinfo.iterator();
//             while (it.next()) |entry| {
//                 allocator.free(entry.value_ptr.*);
//             }
//             rinfo.deinit();
//         }
//
//         const cmd = info.get("2") orelse &.{};
//         const mark = info.get("3") orelse &.{};
//
//         if (std.mem.eql(u8, cmd, "CONNECT")) {
//             const ip = info.get("6") orelse &.{};
//             const port_str = info.get("7") orelse &.{};
//             const port = try std.fmt.parseInt(u16, std.mem.span(port_str), 10);
//
//             const targetAddr = try net.Address.parseIp(std.mem.span(ip), port);
//             const conn = try net.tcpConnectToAddress(targetAddr);
//
//             sess.mutex.lock();
//             defer sessions_mutex.unlock();
//             const mark_str = try std.fmt.allocPrint(allocator, "{s}", .{mark});
//             defer allocator.free(mark_str);
//
//             const sess = try newSession(allocator, conn);
//             try sessions.put(mark_str, sess);
//
//             try rinfo.put("4", try allocator.dupe(u8, "OK"));
//         } else if (std.mem.eql(u8, cmd, "FORWARD")) {
//             sessions_mutex.lock();
//             defer sessions_mutex.unlock();
//             const mark_str = try std.fmt.allocPrint(allocator, "{s}", .{mark});
//             defer allocator.free(mark_str);
//
//             if (sessions.get(mark_str)) |sess| {
//                 data = info.get("1") orelse &.{};
//                 try sess.write(data);
//                 try rinfo.put("4", try allocator.dupe(u8, "OK"));
//             } else {
//                 try rinfo.put("4", try allocator.dupe(u8, "FAIL"));
//                 try rinfo.put("5", try allocator.dupe(u8, "session is closed"));
//             }
//         } else if (std.mem.eql(u8, cmd, "READ")) {
//             sessions_mutex.lock();
//             defer sessions_mutex.unlock();
//             const mark_str = try std.fmt.allocPrint(allocator, "{s}", .{mark});
//             defer allocator.free(mark_str);
//
//             if (sessions.get(mark_str)) |sess| {
//                 try rinfo.put("4", try allocator.dupe(u8, "OK"));
//                 if (sess.buf.items.len > 0) {
//                     try rinfo.put("1", try allocator.dupe(u8, sess.buf.items));
//                     sess.buf.clearRetainingCapacity();
//                 }
//             } else {
//                 try rinfo.put("4", try allocator.dupe(u8, "FAIL"));
//                 try rinfo.put("5", try allocator.dupe(u8, "session is closed"));
//             }
//         } else if (std.mem.eql(u8, cmd, "DISCONNECT")) {
//             sessions_mutex.lock();
//             defer sessions_mutex.unlock();
//             const mark_str = try std.fmt.allocPrint(allocator, "{s}", .{mark});
//             defer allocator.free(mark_str);
//
//             if (sessions.get(mark_str)) |sess| {
//                 sessions.remove(mark_str);
//                 sess.deinit();
//                 allocator.destroy(sess);
//             }
//         } else {
//             // 默认情况
//             const hello = try base64decode(neoreg_hello);
//             defer allocator.free(hello);
//             try response.writer().print("{s}", .{hello});
//             return;
//         }
//
//         data = try blv_encode(rinfo);
//         defer allocator.free(data);
//
//         const encoded = try base64encode(data);
//         defer allocator.free(encoded);
//
//         try response.writer().print("{s}", .{encoded});
//     } else {
//         const hello = try base64decode(neoreg_hello);
//         defer allocator.free(hello);
//         try response.writer().print("{s}", .{hello});
//     }
// }