const std = @import("std");
const coder_map = @import("code_map.zig");
const session_map = @import("session.zig");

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

const HTTPCODE = 200;
const USE_REQUEST_TEMPLATE = 0; // 原代码未定义，这里设为0
const START_INDEX = 0; // 原代码未定义，这里设为0
const END_INDEX = 0; // 原代码未定义，这里设为0

var coder: coder_map.CODER = undefined;

const neoreg_hello = "6UNI/jhLR7X7fqPmY+m0BofOMNXNbVV2XNbiEVEODRxUbshHWKXC/mQWx0SNYVDFx1bKY0VDjcS3RcS/nGIOzVA0XOdI/cy=";

const SessionMap = std.StringHashMap(*session_map.Session);
var sessions: SessionMap = undefined;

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

    // 解析监听地址
    const listen_addr_str = args[1];
    var listen_addr: net.Address = undefined;
    if (!std.mem.containsAtLeast(u8, listen_addr_str, 1, ":")) {
        listen_addr = try net.Address.parseIp("0.0.0.0", try std.fmt.parseInt(u16, listen_addr_str, 10));
    } else {
        listen_addr = try net.Address.parseIp("127.0.0.1", try std.fmt.parseInt(u16, listen_addr_str, 10));
    }

    // 绑定地址和端口
    var listener = try listen_addr.listen(.{ .reuse_address = true });

    // var server = try listen_addr.listen(.{.reuse_address = true});
    std.log.info("Listening on {s}", .{listen_addr_str});

    // session管理器
    sessions = SessionMap.init(allocator);
    defer sessions.deinit();

    // neoreg的编解码器
    coder = coder_map.CODER.init();

    // 处理HTTP请求
    while (true) {
        var conn = try listener.accept();
        _ = try std.Thread.spawn(.{}, handleConnection, .{&conn});
    }
}

// 定义命令类型枚举
const Command = enum {
    CONNECT, // 建立连接
    FORWARD, // 转发数据
    READ, // 读取数据
    DISCONNECT, // 断开连接
    UNKNOWN, // 未知命令

    // 从字符串解析命令枚举
    fn fromSlice(str: []const u8) Command {
        if (std.mem.eql(u8, str, "CONNECT")) return .CONNECT;
        if (std.mem.eql(u8, str, "FORWARD")) return .FORWARD;
        if (std.mem.eql(u8, str, "READ")) return .READ;
        if (std.mem.eql(u8, str, "DISCONNECT")) return .DISCONNECT;
        return .UNKNOWN;
    }
};
fn handleConnection(conn: *net.Server.Connection) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();
    // 为HTTP解析分配缓冲区
    var read_buffer: [8192]u8 = undefined;
    var http_server = std.http.Server.init(conn.*, &read_buffer);

    // 循环处理同一连接上的多个请求
    while (http_server.state == .ready) {
        // 接收并解析HTTP请求头
        var requests = http_server.receiveHead() catch |err| {
            // 处理连接关闭或解析错误
            switch (err) {
                error.HttpHeadersUnreadable => return,
                else => {
                    std.log.err("Failed to receive request: {}", .{err});
                    return;
                },
            }
        };
        // _ = requests;
        handle_requests(allocator, &requests) catch |err| {
            std.debug.print("{}", .{err});
        };
    }
}

fn handle_requests(allocator: std.mem.Allocator, req: *std.http.Server.Request) !void {

    // when the connection established, read the data from the client.
    var request_buf = [_]u8{0} ** 4096;
    const n = try read(req, &request_buf);
    const body = request_buf[0..n];

    if (n == 0) {
        // the first request. decode the hello info and send it back.
        const base64out = try coder.base64decode(allocator, neoreg_hello);
        defer allocator.free(base64out);
        _ = try write(req, base64out);
    } else {
        // decode the data.
        const base64out = try coder.base64decode(allocator, body);
        defer allocator.free(base64out);
        var info = try coder.blv_decode(allocator, base64out);
        // defer {
        //     var it = info.iterator();
        //     while (it.next()) |entry| {
        //         std.debug.print("{}:{s}\n", .{entry.key_ptr.*, entry.value_ptr.*});
        //         allocator.free(entry.value_ptr.*);
        //     }
        //     info.deinit();
        // }
        var rinfo = std.AutoHashMap(u8, []const u8).init(allocator);
        defer rinfo.deinit();

        // 解析命令（从字段中提取并转换为枚举）
        const cmd_str = info.get(CMD).?;
        const cmd = Command.fromSlice(cmd_str);
        const mark = info.get(MARK).?;

        // 使用 switch 处理枚举命令（替代字符串比较）
        std.debug.print("{s},{s}\n", .{ cmd_str, mark });
        switch (cmd) {
            .CONNECT => {
                const ip = info.get(IP).?;
                const port_str = info.get(PORT).?;
                const port = try std.fmt.parseInt(u16, port_str, 10);
                // const port = try std.fmt.parseInt(u16, "9000", 10);

                // 解析目标地址并建立连接
                const address = try net.Address.parseIp(ip, port);
                const re_conn = try net.tcpConnectToAddress(address);

                const sess = try allocator.create(session_map.Session);
                sess.* = try session_map.Session.init(allocator, re_conn);
                _ = try sess.start();

                try sessions.put(mark, sess);
                // std.debug.print("Successfully created session with mark: {s}:{?}\n", .{mark, sess});

                const status = "OK";
                try rinfo.put(STATUS, status);
            },

            .FORWARD => {
                std.debug.print("Trying to get session with mark: {s}. sessions {}\n", .{ mark, sessions.count() });
                const session: ?*session_map.Session = sessions.get(mark);
                // std.debug.print("Found session: {?}\n", .{session});
                if (session) |sess| {
                    const data = info.get(DATA).?;
                    std.debug.print("forward: {s}", .{data});
                    // 通过 if-else 处理可能的错误
                    if (sess.write(data)) |_| {
                        // 写入成功，保持 STATUS 为 "OK"
                        try rinfo.put(STATUS, "OK");
                    } else |err| {
                        // 写入失败，处理错误
                        try rinfo.put(STATUS, "FAIL");
                        const err_str = try std.fmt.allocPrint(allocator, "{!}", .{err});
                        defer allocator.free(err_str);
                        try rinfo.put(ERROR, err_str);
                    }
                    try rinfo.put(STATUS, "OK");
                } else {
                    try rinfo.put(STATUS, "FAIL");
                    try rinfo.put(ERROR, "session is closed");
                }
            },

            .READ => {
                // 读取会话缓冲区数据
                const session = sessions.get(mark);
                if (session) |sess| {
                    if (sess.closed) {
                        try rinfo.put(STATUS, "FAIL");
                        try rinfo.put(ERROR, "session is closed");
                    } else {
                        const data = try sess.read();
                        if (data.len > 0) {
                            try rinfo.put(DATA, data);
                            sess.buf.clearRetainingCapacity();
                        }
                        try rinfo.put(STATUS, "OK");
                    }
                } else {
                    try rinfo.put(STATUS, "FAIL");
                    try rinfo.put(ERROR, "session is closed");
                }
            },

            .DISCONNECT => {
                // 断开会话并清理
                const session = sessions.get(mark);
                if (session) |sess| {
                    sess.deinit();
                    _ = sessions.remove(mark);
                    try rinfo.put(STATUS, "OK");
                } else {
                    try rinfo.put(STATUS, "FAIL");
                    try rinfo.put(ERROR, "remove session failed");
                }
            },

            .UNKNOWN => {
                const out_unknown = try coder.base64decode(allocator, neoreg_hello);
                // std.log.debug("sending {s}", .{out});
                defer allocator.free(out_unknown);
                _ = try write(req, out_unknown);
            },
        }

        const encoded = try coder.blv_encode(allocator, rinfo);
        // defer allocator.free(encoded);
        const data = try coder.base64encode(allocator, encoded);
        // defer allocator.free(data);

        _ = try write(req, data);
    }
}

fn read(request: *std.http.Server.Request, data: []u8) !usize {
    const reader = try request.*.reader();
    // defer allocator.free(request_buf);
    const n = try reader.readAll(data);
    return n;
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
