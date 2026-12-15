using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;

namespace ChiikawaDesktopWin;

/// Lightweight localhost-only HTTP server (127.0.0.1:<port>) using TcpListener so it
/// never requires Windows URLACL admin permissions or firewall prompts.
public sealed class AgentBridgeServer : IDisposable
{
    public sealed class EventPayload
    {
        [JsonPropertyName("tool")] public string? Tool { get; set; }
        [JsonPropertyName("state")] public string State { get; set; } = "";
        [JsonPropertyName("message")] public string? Message { get; set; }
        [JsonPropertyName("character")] public string? Character { get; set; }
    }

    private readonly int _port;
    private readonly Func<EventPayload, Dictionary<string, object?>> _onEvent;
    private readonly Func<Dictionary<string, object?>> _onStatus;
    private readonly Func<Dictionary<string, object?>>? _onWake;
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;

    public AgentBridgeServer(
        int port,
        Func<EventPayload, Dictionary<string, object?>> onEvent,
        Func<Dictionary<string, object?>> onStatus,
        Func<Dictionary<string, object?>>? onWake = null)
    {
        _port = port;
        _onEvent = onEvent;
        _onStatus = onStatus;
        _onWake = onWake;
    }

    public void Start()
    {
        if (_listener != null) return;
        try
        {
            _cts = new CancellationTokenSource();
            _listener = new TcpListener(IPAddress.Loopback, _port);
            _listener.Start();
            DiagnosticsLog.Write("AgentBridge", new[] { $"Listening on http://127.0.0.1:{_port}" });
            _ = AcceptLoopAsync(_cts.Token);
        }
        catch (Exception ex)
        {
            DiagnosticsLog.Write("AgentBridge", new[] { $"Failed to bind 127.0.0.1:{_port}: {ex.Message}" });
            _listener = null;
        }
    }

    private async Task AcceptLoopAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested && _listener != null)
        {
            try
            {
                var client = await _listener.AcceptTcpClientAsync(token);
                _ = HandleClientAsync(client, token);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                // Ignore transient socket errors
            }
        }
    }

    private async Task HandleClientAsync(TcpClient client, CancellationToken token)
    {
        using (client)
        {
            try
            {
                client.ReceiveTimeout = 3000;
                client.SendTimeout = 3000;
                using var stream = client.GetStream();

                var buffer = new byte[16384];
                using var ms = new MemoryStream();
                int headerEnd = -1;
                int contentLength = 0;

                while (!token.IsCancellationRequested)
                {
                    int read = await stream.ReadAsync(buffer, 0, buffer.Length, token);
                    if (read <= 0) break;
                    ms.Write(buffer, 0, read);
                    if (ms.Length > 65536) break;

                    var data = ms.ToArray();
                    if (headerEnd < 0)
                    {
                        headerEnd = FindHeaderEnd(data);
                        if (headerEnd >= 0)
                        {
                            string headerText = Encoding.UTF8.GetString(data, 0, headerEnd);
                            contentLength = ParseContentLength(headerText);
                        }
                    }

                    if (headerEnd >= 0)
                    {
                        int bodyLength = data.Length - (headerEnd + 4);
                        if (bodyLength >= contentLength) break;
                    }
                }

                var raw = ms.ToArray();
                if (headerEnd < 0)
                {
                    await SendJsonAsync(stream, "400 Bad Request", new Dictionary<string, object?> { ["ok"] = false, ["error"] = "Malformed request" });
                    return;
                }

                string headers = Encoding.UTF8.GetString(raw, 0, headerEnd);
                string firstLine = headers.Split("\r\n", 2)[0];
                var parts = firstLine.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length < 2)
                {
                    await SendJsonAsync(stream, "400 Bad Request", new Dictionary<string, object?> { ["ok"] = false, ["error"] = "Invalid request line" });
                    return;
                }

                string method = parts[0].ToUpperInvariant();
                string path = parts[1].Split('?', 2)[0];

                if (method == "OPTIONS")
                {
                    await SendEmptyCorsAsync(stream, "204 No Content");
                    return;
                }

                if (method == "GET" && path == "/health")
                {
                    await SendJsonAsync(stream, "200 OK", new Dictionary<string, object?>
                    {
                        ["ok"] = true,
                        ["app"] = "ChiikawaDesktop",
                        ["port"] = _port
                    });
                    return;
                }

                if (method == "GET" && path == "/status")
                {
                    await SendJsonAsync(stream, "200 OK", _onStatus());
                    return;
                }

                if (method == "POST" && path == "/app/wake")
                {
                    var wakeResult = _onWake != null
                        ? _onWake()
                        : new Dictionary<string, object?> { ["ok"] = true, ["wokeUp"] = false };
                    await SendJsonAsync(stream, "200 OK", wakeResult);
                    return;
                }

                if (method == "POST" && path == "/agent/event")
                {
                    int bodyOffset = headerEnd + 4;
                    int avail = Math.Min(contentLength, Math.Max(0, raw.Length - bodyOffset));
                    string bodyJson = Encoding.UTF8.GetString(raw, bodyOffset, avail);
                    try
                    {
                        var payload = JsonSerializer.Deserialize<EventPayload>(bodyJson);
                        if (payload == null || string.IsNullOrWhiteSpace(payload.State))
                        {
                            await SendJsonAsync(stream, "400 Bad Request", new Dictionary<string, object?> { ["ok"] = false, ["error"] = "Missing state" });
                            return;
                        }
                        var result = _onEvent(payload);
                        await SendJsonAsync(stream, "200 OK", result);
                    }
                    catch (Exception ex)
                    {
                        await SendJsonAsync(stream, "400 Bad Request", new Dictionary<string, object?> { ["ok"] = false, ["error"] = ex.Message });
                    }
                    return;
                }

                await SendJsonAsync(stream, "404 Not Found", new Dictionary<string, object?> { ["ok"] = false, ["error"] = $"Not found: {method} {path}" });
            }
            catch
            {
                // Ignore client disconnect errors
            }
        }
    }

    private static int FindHeaderEnd(byte[] data)
    {
        for (int i = 0; i <= data.Length - 4; i++)
        {
            if (data[i] == '\r' && data[i + 1] == '\n' && data[i + 2] == '\r' && data[i + 3] == '\n')
            {
                return i;
            }
        }
        return -1;
    }

    private static int ParseContentLength(string headerText)
    {
        foreach (var line in headerText.Split("\r\n"))
        {
            if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
            {
                var val = line["Content-Length:".Length..].Trim();
                return int.TryParse(val, out int len) ? Math.Max(0, len) : 0;
            }
        }
        return 0;
    }

    private static async Task SendEmptyCorsAsync(NetworkStream stream, string status)
    {
        string header = $"HTTP/1.1 {status}\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        byte[] headerBytes = Encoding.UTF8.GetBytes(header);
        await stream.WriteAsync(headerBytes, 0, headerBytes.Length);
        await stream.FlushAsync();
    }

    private static async Task SendJsonAsync(NetworkStream stream, string status, Dictionary<string, object?> payload)
    {
        byte[] body = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(payload));
        string header = $"HTTP/1.1 {status}\r\nContent-Type: application/json; charset=utf-8\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n";
        byte[] headerBytes = Encoding.UTF8.GetBytes(header);
        await stream.WriteAsync(headerBytes, 0, headerBytes.Length);
        await stream.WriteAsync(body, 0, body.Length);
        await stream.FlushAsync();
    }

    public void Dispose()
    {
        try { _cts?.Cancel(); } catch { }
        try { _listener?.Stop(); } catch { }
        _listener = null;
        _cts?.Dispose();
        _cts = null;
    }
}
