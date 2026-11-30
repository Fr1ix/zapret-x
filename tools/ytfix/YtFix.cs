using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;

// ZAPRET X - YouTube video route.
//
// Provider blocks TCP/443 to the foreign googlevideo nodes that the player is
// assigned to, but the ISP Google cache node serves the same content fine.
// The cache node only answers for its own hostname family, so this proxy:
//   1. terminates TLS for *.googlevideo.com (local CA, trusted in the browser),
//   2. rewrites Host to the cache family hostname,
//   3. re-encrypts the request to the cache node (SNI = cache family hostname).
// TLS inside is transparent to us: we only change HTTP headers.
class YtFix
{
    static string logPath;
    static string cacheHost = "rr1---sn-xguxaxjvh-g1oe.googlevideo.com";
    static string torProxy = "127.0.0.1:9050";
    static List<string> cacheIps = new List<string>();
    static List<string> seeds = new List<string>();
    static X509Certificate2 serverCert;
    static readonly object sync = new object();
    static int counter = 0;

    static void Log(string s)
    {
        try
        {
            lock (sync)
            {
                File.AppendAllText(logPath, DateTime.Now.ToString("HH:mm:ss.fff") + " " + s + Environment.NewLine);
            }
        }
        catch { }
    }

    static void Main()
    {
        string dir = Path.GetDirectoryName(typeof(YtFix).Assembly.Location);
        logPath = Path.Combine(dir, "ytfix.log");
        string conf = Path.Combine(dir, "ytfix.conf");
        int port = 8843;
        string pfx = Path.Combine(dir, "leaf.pfx");
        string pfxPass = "ytfix";

        if (File.Exists(conf))
        {
            foreach (string raw in File.ReadAllLines(conf))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                int eq = line.IndexOf('=');
                if (eq < 0) continue;
                string k = line.Substring(0, eq).Trim().ToLowerInvariant();
                string v = line.Substring(eq + 1).Trim();
                if (k == "port") { int p; if (int.TryParse(v, out p)) port = p; }
                else if (k == "cache") { foreach (string i in v.Split(',')) if (i.Trim().Length > 0) cacheIps.Add(i.Trim()); }
                else if (k == "seed") { foreach (string i in v.Split(',')) if (i.Trim().Length > 0) seeds.Add(i.Trim()); }
                else if (k == "cachehost") cacheHost = v;
                else if (k == "tor") torProxy = v;
                else if (k == "pfx") pfx = v;
                else if (k == "pfxpass") pfxPass = v;
            }
        }
        if (cacheIps.Count == 0) { cacheIps.Add("109.195.169.76"); cacheIps.Add("109.195.169.77"); }
        if (seeds.Count == 0) seeds.Add(cacheHost);

        try { serverCert = new X509Certificate2(pfx, pfxPass); }
        catch (Exception ex) { Log("FATAL cert: " + ex.Message); return; }

        Thread refresher = new Thread(delegate() {
            while (true)
            {
                try { Refresh(); } catch { }
                Thread.Sleep(120000);
            }
        });
        refresher.IsBackground = true;
        refresher.Start();

        TcpListener listener = new TcpListener(IPAddress.Loopback, port);
        listener.Start(512);
        Log("mitm listening 127.0.0.1:" + port + " cachehost=" + cacheHost);
        while (true)
        {
            TcpClient client = listener.AcceptTcpClient();
            Thread t = new Thread(delegate() { Handle(client); });
            t.IsBackground = true;
            t.Start();
        }
    }

    static void Refresh()
    {
        List<string> all = new List<string>();
        lock (sync) { foreach (string s in cacheIps) all.Add(s); }
        foreach (string seed in seeds)
        {
            try
            {
                foreach (IPAddress ip in Dns.GetHostAddresses(seed))
                {
                    if (ip.AddressFamily != AddressFamily.InterNetwork) continue;
                    string s = ip.ToString();
                    if (!all.Contains(s)) all.Add(s);
                }
            }
            catch { }
        }
        List<string> alive = new List<string>();
        foreach (string ip in all) if (CanConnect(ip, 443, 2000)) alive.Add(ip);
        if (alive.Count > 0) { lock (sync) { cacheIps = alive; } }
        Log("cache=" + string.Join(",", cacheIps.ToArray()));
    }

    static bool CanConnect(string host, int port, int ms)
    {
        TcpClient t = new TcpClient();
        try
        {
            IAsyncResult ar = t.BeginConnect(host, port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(ms)) return false;
            t.EndConnect(ar);
            return true;
        }
        catch { return false; }
        finally { try { t.Close(); } catch { } }
    }

    static string PickCache()
    {
        lock (sync)
        {
            if (cacheIps.Count == 0) return null;
            counter++;
            if (counter < 0) counter = 0;
            return cacheIps[counter % cacheIps.Count];
        }
    }

    static bool IsGooglevideo(string host)
    {
        if (host == null) return false;
        host = host.ToLowerInvariant();
        return host == "googlevideo.com" || host.EndsWith(".googlevideo.com");
    }

    static void Handle(TcpClient client)
    {
        try
        {
            client.NoDelay = true;
            NetworkStream ns = client.GetStream();
            ns.ReadTimeout = 20000;
            string header = ReadHeader(ns, null);
            if (header == null) return;
            string[] lines = header.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            string[] parts = lines[0].Split(' ');
            if (parts.Length < 2) return;
            string method = parts[0];
            string target = parts[1];
            if (method != "CONNECT")
            {
                WriteAll(ns, "HTTP/1.1 405 Method Not Allowed\r\n\r\n");
                return;
            }
            string host = target;
            int port = 443;
            int colon = target.LastIndexOf(':');
            if (colon > 0)
            {
                host = target.Substring(0, colon);
                int p;
                if (int.TryParse(target.Substring(colon + 1), out p)) port = p;
            }
            if (IsGooglevideo(host)) Mitm(client, ns, host);
            else Tunnel(ns, host, port);
        }
        catch (Exception ex) { Log("ERR handle: " + ex.Message); }
        finally { try { client.Close(); } catch { } }
    }

    static void Tunnel(NetworkStream clientStream, string host, int port)
    {
        TcpClient up = new TcpClient();
        try
        {
            IAsyncResult ar = up.BeginConnect(host, port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(5000)) return;
            up.EndConnect(ar);
            WriteAll(clientStream, "HTTP/1.1 200 Connection Established\r\n\r\n");
            NetworkStream us = up.GetStream();
            Thread t1 = new Thread(delegate() { Copy(clientStream, us); });
            t1.IsBackground = true;
            Thread t2 = new Thread(delegate() { Copy(us, clientStream); });
            t2.IsBackground = true;
            t1.Start(); t2.Start(); t1.Join(); t2.Join();
        }
        catch { }
        finally { try { up.Close(); } catch { } }
    }

    static void Mitm(TcpClient client, NetworkStream clientStream, string reqHost)
    {
        WriteAll(clientStream, "HTTP/1.1 200 Connection Established\r\n\r\n");
        SslStream ssl = new SslStream(clientStream, false);
        try
        {
            ssl.AuthenticateAsServer(serverCert, false, SslProtocols.Tls12, false);
        }
        catch (Exception ex) { Log("TLS server fail: " + ex.Message); return; }

        while (true)
        {
            ssl.ReadTimeout = 60000;
            string requestHeader = ReadHeader(ssl, null);
            if (requestHeader == null) break;
            string[] lines = requestHeader.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            if (lines.Length == 0) break;
            string[] first = lines[0].Split(' ');
            if (first.Length < 3) break;
            string method = first[0];
            string target = first[1];

            int contentLength = -1;
            bool chunked = false;
            for (int i = 1; i < lines.Length; i++)
            {
                string ln = lines[i];
                if (ln.Length == 0) continue;
                string lower = ln.ToLowerInvariant();
                if (lower.StartsWith("content-length:")) { int cl; if (int.TryParse(ln.Substring(15).Trim(), out cl)) contentLength = cl; }
                else if (lower.StartsWith("transfer-encoding:") && lower.Contains("chunked")) chunked = true;
            }

            byte[] body = new byte[0];
            if (chunked) body = ReadChunked(ssl);
            else if (contentLength > 0) body = ReadExactly(ssl, contentLength);

            // Requests for the cache family go to the ISP cache node (fast).
            // Foreign families that the provider blocks are sent through Tor:
            // slow, but they actually work, so playback continues instead of stalling.
            bool viaTor = (torProxy.Length > 0) && Family(reqHost).Length > 0 && Family(reqHost) != Family(cacheHost);
            string upHost = viaTor ? reqHost : cacheHost;
            Stream upStream = null;
            TcpClient upTcp = null;
            Socket upSock = null;
            if (viaTor)
            {
                upSock = ConnectViaSocks(torProxy, reqHost, 443);
                if (upSock == null) { Log("tor-fail " + reqHost); break; }
                upStream = new NetworkStream(upSock, true);
            }
            else
            {
                string cacheIp = PickCache();
                if (cacheIp == null) break;
                upTcp = new TcpClient();
                upTcp.NoDelay = true;
                IAsyncResult ar = upTcp.BeginConnect(cacheIp, 443, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(5000)) { upTcp.Close(); break; }
                upTcp.EndConnect(ar);
                upStream = upTcp.GetStream();
            }
            SslStream us = new SslStream(upStream, false, ValidateCert);
            us.AuthenticateAsClient(upHost);

            StringBuilder req = new StringBuilder();
            req.Append(method).Append(' ').Append(target).Append(' ').Append(first[2]).Append("\r\n");
            for (int i = 1; i < lines.Length; i++)
            {
                string ln = lines[i];
                if (ln.Length == 0) continue;
                string lower = ln.ToLowerInvariant();
                if (lower.StartsWith("host:"))
                {
                    if (viaTor) req.Append(ln).Append("\r\n");
                    continue;
                }
                if (lower.StartsWith("connection:")) continue;
                if (lower.StartsWith("proxy-connection:")) continue;
                if (lower.StartsWith("transfer-encoding:")) continue;
                req.Append(ln).Append("\r\n");
            }
            if (!viaTor) req.Append("Host: ").Append(cacheHost).Append("\r\n");
            if (body.Length > 0) req.Append("Content-Length: ").Append(body.Length).Append("\r\n");
            req.Append("Connection: close\r\n\r\n");
            byte[] reqBytes = Encoding.ASCII.GetBytes(req.ToString());
            us.Write(reqBytes, 0, reqBytes.Length);
            if (body.Length > 0) us.Write(body, 0, body.Length);
            us.Flush();

                        string respHeader = ReadHeader(us, null);
            if (respHeader == null) { Log("no response for " + target.Substring(0, Math.Min(90, target.Length))); break; }
            int status = ParseStatus(respHeader);
            int p1 = target.IndexOf('?');
            Log(method + " " + reqHost + " -> " + status + " itag=" + Param(target, "itag") + " mn=" + Param(target, "mn") + " c=" + Param(target, "c") + " alr=" + Param(target, "alr"));

            StringBuilder resp = new StringBuilder();
            string[] rl = respHeader.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            resp.Append(rl[0]).Append("\r\n");
            for (int i = 1; i < rl.Length; i++)
            {
                string ln = rl[i];
                if (ln.Length == 0) continue;
                if (ln.ToLowerInvariant().StartsWith("connection:")) continue;
                resp.Append(ln).Append("\r\n");
            }
            resp.Append("Connection: close\r\n\r\n");
            byte[] respBytes = Encoding.ASCII.GetBytes(resp.ToString());
            ssl.Write(respBytes, 0, respBytes.Length);
            ssl.Flush();
            Copy(us, ssl);
            try { us.Close(); } catch { }
            if (upTcp != null) { try { upTcp.Close(); } catch { } }
            if (upSock != null) { try { upSock.Close(); } catch { } }
            break;
        }
        try { ssl.Close(); } catch { }
    }

    static string Family(string h)
    {
        if (h == null) return "";
        int i = h.IndexOf("---");
        int j = h.IndexOf(".googlevideo.com");
        if (i < 0 || j < 0 || j <= i) return "";
        return h.Substring(i, j - i).ToLowerInvariant();
    }

    static Socket ConnectViaSocks(string proxy, string host, int port)
    {
        Socket s = null;
        try
        {
            int colon = proxy.LastIndexOf(':');
            string ph = proxy.Substring(0, colon);
            int pp;
            if (!int.TryParse(proxy.Substring(colon + 1), out pp)) return null;
            s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            s.ReceiveTimeout = 30000;
            s.SendTimeout = 30000;
            s.Connect(ph, pp);
            NetworkStream ns = new NetworkStream(s, false);
            byte[] greet = new byte[] { 5, 1, 0 };
            ns.Write(greet, 0, greet.Length);
            ns.Flush();
            byte[] resp = new byte[2];
            if (!ReadFull(ns, resp, 2) || resp[0] != 5 || resp[1] != 0) { s.Close(); return null; }
            byte[] hb = Encoding.ASCII.GetBytes(host);
            byte[] req = new byte[4 + 1 + hb.Length + 2];
            req[0] = 5; req[1] = 1; req[2] = 0; req[3] = 3; req[4] = (byte)hb.Length;
            Array.Copy(hb, 0, req, 5, hb.Length);
            req[5 + hb.Length] = (byte)(port >> 8);
            req[6 + hb.Length] = (byte)(port & 0xFF);
            ns.Write(req, 0, req.Length);
            ns.Flush();
            byte[] head = new byte[4];
            if (!ReadFull(ns, head, 4) || head[0] != 5 || head[1] != 0) { s.Close(); return null; }
            int atyp = head[3];
            int addrLen = 0;
            if (atyp == 1) addrLen = 4;
            else if (atyp == 4) addrLen = 16;
            else if (atyp == 3)
            {
                byte[] lb = new byte[1];
                if (!ReadFull(ns, lb, 1)) { s.Close(); return null; }
                addrLen = lb[0];
            }
            else { s.Close(); return null; }
            byte[] skip = new byte[addrLen + 2];
            if (!ReadFull(ns, skip, skip.Length)) { s.Close(); return null; }
            return s;
        }
        catch
        {
            try { if (s != null) s.Close(); } catch { }
            return null;
        }
    }

    static bool ReadFull(Stream s, byte[] buf, int n)
    {
        int off = 0;
        while (off < n)
        {
            int r = s.Read(buf, off, n - off);
            if (r <= 0) return false;
            off += r;
        }
        return true;
    }

    static bool ValidateCert(object sender, X509Certificate cert, X509Chain chain, SslPolicyErrors errors)
    {
        return true;
    }

    static string Param(string target, string name)
    {
        string key = name + "=";
        int i = target.IndexOf(key, StringComparison.Ordinal);
        if (i < 0) return "";
        int start = i + key.Length;
        int end = target.IndexOf('&', start);
        if (end < 0) end = target.Length;
        string v = target.Substring(start, end - start);
        if (v.Length > 60) v = v.Substring(0, 60);
        return System.Uri.UnescapeDataString(v);
    }

    static int ParseStatus(string header)
    {
        try
        {
            string[] parts = header.Split(' ');
            int code;
            if (parts.Length > 1 && int.TryParse(parts[1], out code)) return code;
        }
        catch { }
        return 0;
    }

    static byte[] ReadExactly(Stream s, int n)
    {
        byte[] buf = new byte[n];
        int off = 0;
        while (off < n)
        {
            int r = s.Read(buf, off, n - off);
            if (r <= 0) break;
            off += r;
        }
        return buf;
    }

    static byte[] ReadChunked(Stream s)
    {
        MemoryStream ms = new MemoryStream();
        byte[] lineBuf = new byte[1];
        while (true)
        {
            string line = ReadLine(s);
            if (line == null) break;
            int semi = line.IndexOf(';');
            if (semi > 0) line = line.Substring(0, semi);
            int size;
            if (!int.TryParse(line.Trim(), System.Globalization.NumberStyles.HexNumber, null, out size)) break;
            if (size == 0)
            {
                ReadLine(s);
                break;
            }
            byte[] chunk = ReadExactly(s, size);
            ms.Write(chunk, 0, chunk.Length);
            ReadLine(s);
        }
        return ms.ToArray();
    }

    static string ReadLine(Stream s)
    {
        StringBuilder sb = new StringBuilder();
        int prev = 0;
        while (true)
        {
            int b = s.ReadByte();
            if (b < 0) return sb.Length > 0 ? sb.ToString() : null;
            if (prev == 13 && b == 10) { sb.Length -= 1; return sb.ToString(); }
            sb.Append((char)b);
            prev = b;
        }
    }

    static void Copy(Stream a, Stream b)
    {
        byte[] buf = new byte[65536];
        try
        {
            while (true)
            {
                int n = a.Read(buf, 0, buf.Length);
                if (n <= 0) break;
                b.Write(buf, 0, n);
                b.Flush();
            }
        }
        catch { }
        try { b.Close(); } catch { }
        try { a.Close(); } catch { }
    }

    static string ReadHeader(Stream s, byte[] unused)
    {
        MemoryStream ms = new MemoryStream();
        byte[] one = new byte[1];
                while (true)
        {
            int r;
            try { r = s.Read(one, 0, 1); }
            catch { return null; }
            if (r <= 0) return null;
            ms.WriteByte(one[0]);
            byte b = one[0];
            if (b == 10)
            {
                long len = ms.Length;
                byte[] arr = ms.GetBuffer();
                if (len >= 4 && arr[len - 4] == 13 && arr[len - 3] == 10 && arr[len - 2] == 13 && arr[len - 1] == 10)
                {
                    return Encoding.ASCII.GetString(arr, 0, (int)len - 4);
                }
                if (len >= 2 && arr[len - 2] == 13) { }
            }
        }
    }

    static void WriteAll(Stream s, string text)
    {
        try
        {
            byte[] b = Encoding.ASCII.GetBytes(text);
            s.Write(b, 0, b.Length);
            s.Flush();
        }
        catch { }
    }
}
