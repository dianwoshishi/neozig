const std = @import("std");
const net = std.net;
const Session = @import("./session.zig").Session;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    // 连接到本地9000端口的HTTP服务
    const address = try net.Address.parseIp("127.0.0.1", 9000);
    const conn = try net.tcpConnectToAddress(address);
    // 连接会在session.deinit()中自动关闭，无需在此处关闭
    // defer conn.close();

    // 创建并启动会话
    var session = try Session.init(allocator, conn);
    defer session.deinit();
    try session.start();

    // 发送HTTP GET请求
    const request = "GET / HTTP/1.1\r\nHost: localhost:9000\r\nConnection: close\r\n\r\n";
    try session.write(request);

    // 等待响应
    std.time.sleep(2 * std.time.ns_per_s);
    while(!session.closed){
        // 读取响应内容
        // var buffer: [4096]u8 = undefined;
        const bytes_read = try session.read();
        if (bytes_read.len > 0){
            // 打印响应内容
        std.debug.print("HTTP Response:\n{}\n", .{ bytes_read.len });
        }

    }

}
