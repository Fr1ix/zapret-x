using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

class YtFix
{
    static string logPath;
    static List<string> cacheIps = new List<string>();
    static List<string> seeds = new List<string>();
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

    static void Main(string[] args)
    {
        string dir = Path.GetDirectoryName(typeof(YtFix).Assembly.Location);
        logPath = Path.Combine(dir, "ytfix.log");
        string conf = Path.Combine(dir, "ytfix.conf");
        int port = 8843;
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
                if (k == "port")
                {
                    int p;
                    if (int.TryParse(v, out p)) port = p;
                }
                else if (k == "cache")
                {
                    foreach (string item in v.Split(','))
                        if (item.Trim().Length > 0) cacheIps.Add(item.Trim());
                }
                else if (k == "seed")
                {
                    foreach (string item in v.Split(','))
                        if (item.Trim().Length > 0) seeds.Add(item.Trim());
                }
            }
        }
        if (cacheIps.Count == 0)
        {
            cacheIps.Add("109.195.169.76");
            cacheIps.Add("109.195.169.77");
        }

        Thread refresher = new Thread(delegate() {
            while (true)
            {
                try { Refresh(); }
                catch { }
                Thread.Sleep(120000);
            }
        });
        refresher.IsBackground = true;
        refresher.Start();

        TcpListener listener = new TcpListener(IPAddress.Loopback, port);
        listener.Start(512);
        Log("listening 127.0.0.1:" + port);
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
        List<string> found = new List<string>();
        foreach (string seed in seeds)
        {
            try
            {
                IPAddress[] ips = Dns.GetHostAddresses(seed);
                foreach (IPAddress ip in ips)
                {
                    if (ip.AddressFamily != AddressFamily.InterNetwork) continue;
                    string s = ip.ToString();
                    if (!found.Contains(s)) found.Add(s);
                }
            }
            catch { }
        }
        List<string> all = new List<string>();
        foreach (string s in cacheIps) if (!all.Contains(s)) all.Add(s);
        foreach (string s in found) if (!all.Contains(s)) all.Add(s);

        List<string> alive = new List<string>();
        foreach (string ip in all)
        {
            if (CanConnect(ip, 443, 2500)) alive.Add(ip);
        }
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
        if (host.Equals("googlevideo.com", StringComparison.OrdinalIgnoreCase)) return true;
        if (host.EndsWith(".googlevideo.com", StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    static void Handle(TcpClient client)
    {
        TcpClient upstream = null;
        try
        {
            client.NoDelay = true;
            NetworkStream ns = client.GetStream();
            string header = ReadHeader(ns);
            if (header == null) return;
            string[] lines = header.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            string first = lines[0];
            string[] parts = first.Split(' ');
            if (parts.Length < 2) return;
            string method = parts[0];
            string target = parts[1];
            string host = null;
            int port = 443;
            if (method == "CONNECT")
            {
                int colon = target.LastIndexOf(':');
                if (colon > 0)
                {
                    host = target.Substring(0, colon);
                    int p;
                    if (int.TryParse(target.Substring(colon + 1), out p)) port = p;
                }
                else host = target;
            }
            else
            {
                Uri u = null;
                if (Uri.TryCreate(target, UriKind.Absolute, out u)) { host = u.Host; port = u.Port; }
            }
            if (host == null) return;

            string destHost = host;
            int destPort = port;
            bool toCache = IsGooglevideo(host);
            if (toCache)
            {
                string ip = PickCache();
                if (ip != null) { destHost = ip; destPort = 443; }
            }

            upstream = new TcpClient();
            upstream.NoDelay = true;
            IAsyncResult ar = upstream.BeginConnect(destHost, destPort, null, null);
            bool ok = ar.AsyncWaitHandle.WaitOne(toCache ? 4000 : 6000);
            if (!ok || !upstream.Connected)
            {
                Log("fail " + host + " via " + destHost);
                WriteAll(ns, "HTTP/1.1 502 Bad Gateway\r\n\r\n");
                return;
            }
            upstream.EndConnect(ar);
            NetworkStream us = upstream.GetStream();

            if (method == "CONNECT")
            {
                WriteAll(ns, "HTTP/1.1 200 Connection Established\r\n\r\n");
            }
            else
            {
                Uri u = new Uri(target);
                StringBuilder sb = new StringBuilder();
                sb.Append(method).Append(' ').Append(u.PathAndQuery).Append(' ').Append(parts[2]).Append("\r\n");
                for (int i = 1; i < lines.Length; i++)
                {
                    if (lines[i].Length == 0) continue;
                    if (lines[i].StartsWith("Proxy-Connection", StringComparison.OrdinalIgnoreCase)) continue;
                    sb.Append(lines[i]).Append("\r\n");
                }
                sb.Append("\r\n");
                WriteAll(ns, sb.ToString());
            }

            Thread t1 = new Thread(delegate() { Copy(ns, us); });
            t1.IsBackground = true;
            Thread t2 = new Thread(delegate() { Copy(us, ns); });
            t2.IsBackground = true;
            t1.Start();
            t2.Start();
            t1.Join();
            t2.Join();
        }
        catch (Exception ex)
        {
            Log("ERR " + ex.Message);
        }
        finally
        {
            try { client.Close(); } catch { }
            if (upstream != null) { try { upstream.Close(); } catch { } }
        }
    }

    static void Copy(NetworkStream a, NetworkStream b)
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

    static string ReadHeader(NetworkStream ns)
    {
        byte[] data = new byte[8192];
        int len = 0;
        try
        {
            while (len < data.Length)
            {
                int n = ns.Read(data, len, data.Length - len);
                if (n <= 0) return null;
                len += n;
                string s = Encoding.ASCII.GetString(data, 0, len);
                int idx = s.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                if (idx >= 0) return s.Substring(0, idx);
            }
        }
        catch { }
        return null;
    }

    static void WriteAll(NetworkStream ns, string s)
    {
        try
        {
            byte[] b = Encoding.ASCII.GetBytes(s);
            ns.Write(b, 0, b.Length);
            ns.Flush();
        }
        catch { }
    }
}
