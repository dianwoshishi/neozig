const std = @import("std");

// 定义线程参数结构体
const ThreadParams = struct {
    con: std.net.Stream,
    allocator: std.mem.Allocator,
};

// 读线程函数
fn readThread(params: *ThreadParams) !void {
    std.debug.print("Read thread started\n", .{});

    // 创建读取缓冲区
    const buffer_size = 4096;
    var buffer = try params.allocator.alloc(u8, buffer_size);
    defer params.allocator.free(buffer);

    // 用于累加所有接收到的数据
    var total_buffer = std.ArrayList(u8).init(params.allocator);
    defer total_buffer.deinit();

    while (true) {
        const bytes_read = params.con.read(buffer) catch |err| {
            if (err == error.WouldBlock) {
                // 没有数据可用，等待500ms后重试
                std.time.sleep(500 * std.time.ns_per_ms);
                continue;
            } else {
                return err;
            }
        };

        if (bytes_read > 0) {
            std.debug.print("Read {} bytes\n", .{bytes_read});
            // 将当前读取的数据添加到总缓冲区
            try total_buffer.appendSlice(buffer[0..bytes_read]);
        } else if (bytes_read == 0) {
            // 连接关闭
            std.debug.print("Connection closed by remote\n", .{});
            break;
        }
    }

    // 打印完整的响应
    std.debug.print("Received complete data:\n{s}\n", .{total_buffer.items});
    std.debug.print("Total received bytes: {}\n", .{total_buffer.items.len});
}

// 写线程函数
fn writeThread(params: *ThreadParams) !void {
    std.debug.print("Write thread started\n", .{});

    // 创建HTTP GET请求
    const host = "127.0.0.1";
    const port = 8080;
    const path = "/";
    const http_request = try std.fmt.allocPrint(params.allocator, "GET {s} HTTP/1.1\r\nHost: {s}:{}\r\nConnection: close\r\n\r\n", .{ path, host, port });
    defer params.allocator.free(http_request);

    // 非阻塞发送HTTP请求
    std.debug.print("Sending HTTP GET request to {s}{s}\n", .{ host, path });
    var total_written: usize = 0;
    while (total_written < http_request.len) {
        const bytes_written = params.con.write(http_request[total_written..]) catch |err| {
            if (err == error.WouldBlock) {
                // 暂时无法写入，等待100ms后重试
                std.time.sleep(100 * std.time.ns_per_ms);
                continue;
            } else {
                return err;
            }
        };

        total_written += bytes_written;
        std.debug.print("Wrote {} bytes (total: {})\n", .{ bytes_written, total_written });
    }

    if (total_written == http_request.len) {
        std.debug.print("Successfully sent all {} bytes\n", .{total_written});
    } else {
        std.debug.print("Failed to send all data. Sent {} of {} bytes\n", .{ total_written, http_request.len });
    }
}

pub fn main() void {

    // 初始化内存分配器
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    // 设置连接参数
    const host = "127.0.0.1";
    const port = 8080;
    const address = std.net.Address.parseIp(host, port) catch |err| {
        std.debug.print("Failed to parse address: {}", .{err});
        return;
    };

    // 建立TCP连接
    const con = std.net.tcpConnectToAddress(address) catch |err| {
        std.debug.print("Failed to connect: {}", .{err});
        return;
    };
    defer con.close(); // 确保连接会被关闭

    std.debug.print("Connected to {s}:{}\n", .{ host, port });

    // 准备线程参数
    var params = ThreadParams{
        .con = con,
        .allocator = allocator,
    };
    // 在windows上运行时，存在问题，必须要先启动写线程，再启动读线程。否则读线程会阻塞stream，
    // 导致写线程无法写入数据。
    // 在linux上运行时，没有这个问题。

    // 启动读线程
    const read_thread = std.Thread.spawn(.{}, readThread, .{&params}) catch |err| {
        std.debug.print("Failed to spawn read thread: {}", .{err});
        return;
    };

    // 等待10秒
    std.debug.print("Waiting 10 seconds before starting read thread...\n", .{});
    std.time.sleep(10 * std.time.ns_per_s);

    // 启动写线程
    const write_thread = std.Thread.spawn(.{}, writeThread, .{&params}) catch |err| {
        std.debug.print("Failed to spawn write thread: {}", .{err});
        return;
    };
    // 等待线程完成
    write_thread.join();
    read_thread.join();

    std.debug.print("All threads completed\n", .{});
}
