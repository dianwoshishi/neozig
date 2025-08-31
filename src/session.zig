const std = @import("std");
const net = std.net;
const READBUF = 1024;
const MAXREADSIZE = 1024 * 1024;

pub const Session = struct {
    conn: net.Stream,
    buf: std.ArrayList(u8),
    input: std.ArrayList([]u8),
    closed: bool = true,
    // 添加互斥锁以处理并发访问
    mutex: std.Thread.Mutex = .{},

    pub fn init(allocator: std.mem.Allocator, conn: net.Stream) !Session {
        const sess: Session = .{ .conn = conn, .buf = std.ArrayList(u8).init(allocator), .input = std.ArrayList([]u8).init(allocator), .closed = false };

        return sess;
    }

    pub fn start(self: *Session) !void {
        // 启动读取协程
        _ = try std.Thread.spawn(.{}, Session.readRoutine, .{self});
        // 启动写入协程
        _ = try std.Thread.spawn(.{}, Session.writeRoutine, .{self});
    }

    pub fn deinit(self: *Session) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.closed = true;
        self.conn.close();
        self.buf.deinit();

        // 释放input中的每个元素和列表本身
        for (self.input.items) |item| {
            self.input.allocator.free(item);
        }
        self.input.deinit();
    }

    pub fn write(self: *Session, buf: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.closed) {
            return error.ConnClosed;
        }

        // 复制数据并添加到输入队列
        const duped = try self.input.allocator.dupe(u8, buf);
        try self.input.append(duped);
    }

    pub fn read(self: *Session) ![]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.closed) {
            return error.ConnClosed;
        }

        // 复制数据而不是返回内部指针
        const data = try self.buf.allocator.dupe(u8, self.buf.items);
        self.buf.shrinkRetainingCapacity(0);
        return data;
    }

    // 写线程函数
    pub fn writeRoutine(self: *@This()) !void {
        // std.debug.print("enter write routine!\n", .{});

        while (!self.closed) {
            self.mutex.lock();
            const input_len = self.input.items.len;
            self.mutex.unlock();

            if (input_len == 0) {
                std.time.sleep(100 * std.time.ns_per_ms); // 更短的睡眠时间提高响应速度
                continue;
            }

            // 取出第一个元素并从列表中移除
            var node: []u8 = undefined;
            {
                self.mutex.lock();
                defer self.mutex.unlock();
                if (self.input.items.len > 0) {
                    node = self.input.orderedRemove(0);
                } else {
                    continue;
                }
            }

            // 写入数据
            _ = try self.conn.write(node);
            // std.debug.print("write into socks: {s}\n", .{node});

            // 释放已发送的数据
            {
                self.mutex.lock();
                defer self.mutex.unlock();
                self.input.allocator.free(node);
            }
        }
    }

    // 读线程函数
    pub fn readRoutine(self: *@This()) !void {
        // std.debug.print("enter read routine!\n", .{});
        var buf: [READBUF]u8 = undefined;
        var count: usize = 0;

        while (!self.closed) {
            // 读取数据
            const n = self.conn.read(&buf) catch |err| {
                std.log.err("Read error: {}", .{err});
                self.mutex.lock();
                self.closed = true;
                self.mutex.unlock();
                return err;
            };

            if (n == 0) { // 连接关闭
                std.debug.print("Connection closed by remote\n", .{});
                self.mutex.lock();
                self.closed = true;
                self.mutex.unlock();
                break;
            }

            // 等待缓冲区有空间
            while (true) {
                self.mutex.lock();
                const has_space = self.buf.items.len <= MAXREADSIZE;
                self.mutex.unlock();

                if (has_space) break;
                std.time.sleep(10 * std.time.ns_per_ms);
            }

            // 将读取的数据添加到缓冲区
            self.mutex.lock();
            try self.buf.appendSlice(buf[0..n]);
            self.mutex.unlock();

            count += 1;
            // std.debug.print("read {} * {} bytes data from remote\n", .{ count, n });
        }
    }
};
