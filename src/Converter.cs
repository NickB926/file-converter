using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

// Note: written in C# 5 so the compiler that ships with Windows can build it.
namespace FileConverter
{
    public enum Kind { Unknown, Image, Audio, Video }

    /// <summary>Converts one file at a time. Images use Windows' own codecs; everything else uses ffmpeg.</summary>
    public class Converter
    {
        public static readonly string[] ImageIn = { "png", "jpg", "jpeg", "jfif", "webp", "bmp", "gif", "tif", "tiff", "ico",
            "heic", "heif", "avif", "jxl", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "psd", "tga", "jp2", "exr", "ppm", "pcx" };
        public static readonly string[] AudioIn = { "mp3", "wav", "flac", "m4a", "aac", "ogg", "opus", "wma", "aif", "aiff", "ac3", "amr" };
        public static readonly string[] VideoIn = { "mp4", "mkv", "webm", "mov", "avi", "wmv", "flv", "m4v", "mpg", "mpeg", "ts", "mts", "3gp", "ogv" };

        public static readonly string[] ImageOut = { "png", "jpg", "webp", "avif", "bmp", "gif", "tiff", "ico" };
        public static readonly string[] AudioOut = { "mp3", "wav", "flac", "m4a", "ogg", "opus" };
        public static readonly string[] VideoOut = { "mp4", "mkv", "webm", "mov", "avi" };

        public readonly string Ffmpeg = FindFfmpeg();
        readonly object gate = new object();
        Process running;
        volatile bool cancelled;

        public bool Cancelled { get { return cancelled; } }
        public void Reset() { cancelled = false; }

        public void Cancel()
        {
            cancelled = true;
            lock (gate)
            {
                if (running != null) try { running.Kill(); } catch { }
            }
        }

        static string FindFfmpeg()
        {
            var dirs = new List<string> { AppDomain.CurrentDomain.BaseDirectory };
            dirs.AddRange((Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'));
            foreach (string dir in dirs)
            {
                try
                {
                    string d = dir.Trim().Trim('"');
                    if (!Path.IsPathRooted(d)) continue;
                    string exe = Path.Combine(d, "ffmpeg.exe");
                    if (File.Exists(exe)) return exe;
                }
                catch (ArgumentException) { }
            }
            return null;
        }

        public static string Ext(string path) { return Path.GetExtension(path).TrimStart('.').ToLowerInvariant(); }

        public static Kind KindOf(string path)
        {
            string e = Ext(path);
            if (ImageIn.Contains(e)) return Kind.Image;
            if (AudioIn.Contains(e)) return Kind.Audio;
            if (VideoIn.Contains(e)) return Kind.Video;
            return Kind.Unknown;
        }

        public static bool NeedsFfmpeg(string target)
        {
            return target == "webp" || target == "avif" || !ImageOut.Contains(target);
        }

        /// <summary>Returns null when the conversion is possible, otherwise a short reason.</summary>
        public string WhyNot(string path, string target)
        {
            Kind kind = KindOf(path);
            bool gif = Ext(path) == "gif";
            bool ok;
            if (kind == Kind.Image)
            {
                if (gif && target == "gif") return "Already a GIF";
                ok = ImageOut.Contains(target) || (gif && VideoOut.Contains(target));
            }
            else if (kind == Kind.Audio) ok = AudioOut.Contains(target);
            else if (kind == Kind.Video) ok = VideoOut.Contains(target) || AudioOut.Contains(target) || target == "gif";
            else return "Unsupported file";

            if (!ok) return kind + " can't become " + target.ToUpperInvariant();
            if (Ffmpeg == null && (kind != Kind.Image || NeedsFfmpeg(target))) return "Needs ffmpeg";
            return null;
        }

        /// <summary>Converts a file and returns the path written. Never overwrites an existing file.</summary>
        public string Convert(string source, string target, string outDir, int quality, Action<int> progress)
        {
            string why = WhyNot(source, target);
            if (why != null) throw new InvalidOperationException(why);
            if (!File.Exists(source)) throw new FileNotFoundException("File not found");

            string dir = string.IsNullOrEmpty(outDir) ? Path.GetDirectoryName(Path.GetFullPath(source)) : outDir;
            Directory.CreateDirectory(dir);
            // Work in a temporary file so a failed or cancelled job never leaves a half-written result.
            string temp = Path.Combine(dir, "~convert-" + Guid.NewGuid().ToString("N") + "." + target);
            try
            {
                bool animated = Ext(source) == "gif" && (target == "webp" || VideoOut.Contains(target));
                if (KindOf(source) == Kind.Image && !animated) ConvertImage(source, target, temp, quality);
                else RunFfmpeg(source, MediaArgs(target, quality), temp, progress);

                if (cancelled) throw new OperationCanceledException();
                return MoveToFreeName(temp, dir, Path.GetFileNameWithoutExtension(source), target);
            }
            finally
            {
                if (File.Exists(temp)) try { File.Delete(temp); } catch (IOException) { }
            }
        }

        static string MoveToFreeName(string temp, string dir, string name, string ext)
        {
            for (int i = 0; ; i++)
            {
                string path = Path.Combine(dir, name + (i == 0 ? "" : " (" + i + ")") + "." + ext);
                if (File.Exists(path) || Directory.Exists(path)) continue;
                try { File.Move(temp, path); return path; }
                catch (IOException) { if (!File.Exists(path)) throw; }
            }
        }

        // ---------- Images ----------

        void ConvertImage(string source, string target, string output, int quality)
        {
            BitmapSource image = LoadImage(source);
            switch (target)
            {
                case "png": Save(new PngBitmapEncoder(), image, output); break;
                case "tiff": Save(new TiffBitmapEncoder { Compression = TiffCompressOption.Lzw }, image, output); break;
                case "bmp": Save(new BmpBitmapEncoder(), Flatten(image), output); break;
                case "jpg": Save(new JpegBitmapEncoder { QualityLevel = quality }, Flatten(image), output); break;
                case "gif": Save(new GifBitmapEncoder(), ToIndexed(image), output); break;
                case "ico": SaveIcon(image, output); break;
                default:
                    WithTempPng(delegate(string png)
                    {
                        Save(new PngBitmapEncoder(), image, png);
                        // State the colour matrix explicitly; viewers guess differently when it is missing.
                        const string color = "scale=out_color_matrix=bt709:out_range=pc,format=yuv444p,setparams=range=pc:colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1";
                        string args = target == "webp"
                            ? "-c:v libwebp -quality " + quality
                            : "-c:v libaom-av1 -still-picture 1 -cpu-used 6 -crf " + Scale(quality, 55, 8)
                              // AVIF stores transparency as a second greyscale picture.
                              + (HasAlpha(image) ? " -filter_complex \"[0:v]format=rgba,split[c][t];[c]" + color + "[v];[t]alphaextract,format=gray,setparams=colorspace=bt709[a]\" -map [v] -map [a]" : " -vf " + color);
                        RunFfmpeg(png, args, output, null);
                    });
                    break;
            }
        }

        static void WithTempPng(Action<string> work)
        {
            string png = Path.Combine(Path.GetTempPath(), "convert-" + Guid.NewGuid().ToString("N") + ".png");
            try { work(png); }
            finally { if (File.Exists(png)) try { File.Delete(png); } catch (IOException) { } }
        }

        BitmapSource LoadImage(string path)
        {
            // Windows drops AVIF transparency, so join the two pictures with ffmpeg. Fails if there is no second one.
            if (Ffmpeg != null && Ext(path) == "avif")
            {
                BitmapSource joined = null;
                try
                {
                    WithTempPng(delegate(string png)
                    {
                        RunFfmpeg(path, "-filter_complex \"[0:v:0]format=rgba[c];[0:v:1]format=gray[t];[c][t]alphamerge\" -frames:v 1 -update 1", png, null);
                        joined = Decode(png);
                    });
                    return joined;
                }
                catch (InvalidDataException) { }
            }
            try { return Decode(path); }
            catch (Exception)
            {
                // Windows has no codec for this one (PSD, TGA, ...): let ffmpeg try.
                if (Ffmpeg == null) throw new InvalidDataException("Windows can't read this image");
                BitmapSource result = null;
                WithTempPng(delegate(string png)
                {
                    try { RunFfmpeg(path, "-frames:v 1 -update 1", png, null); }
                    catch (InvalidDataException) { throw new InvalidDataException("This image is damaged or not supported"); }
                    result = Decode(png);
                });
                return result;
            }
        }

        static BitmapSource Decode(string path)
        {
            using (FileStream stream = File.OpenRead(path))
            {
                BitmapDecoder decoder = BitmapDecoder.Create(stream,
                    BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.IgnoreImageCache, BitmapCacheOption.OnLoad);
                // Icons hold several sizes; use the biggest. Everything else uses the first picture.
                BitmapFrame frame = decoder is IconBitmapDecoder
                    ? decoder.Frames.OrderByDescending(f => f.PixelWidth).First() : decoder.Frames[0];

                BitmapSource image = ToSrgb(frame);
                Transform turn = Orientation(frame, Ext(path));
                if (turn != null) image = new TransformedBitmap(image, turn);
                image = new FormatConvertedBitmap(image, PixelFormats.Bgra32, null, 0);

                // Copy the pixels out so nothing depends on the stream, and settle on 96 dpi.
                int w = image.PixelWidth, h = image.PixelHeight, stride = checked(w * 4);
                byte[] pixels = new byte[checked(stride * h)];
                image.CopyPixels(pixels, stride, 0);
                return Frozen(BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgra32, null, pixels, stride));
            }
        }

        /// <summary>Wide-gamut photos (e.g. from phones) look washed out if their colour profile is simply dropped.</summary>
        static BitmapSource ToSrgb(BitmapFrame frame)
        {
            try
            {
                if (frame.ColorContexts == null || frame.ColorContexts.Count == 0) return frame;
                // Colour conversion ignores transparency, so leave pictures that may have it alone.
                if (HasAlpha(new FormatConvertedBitmap(frame, PixelFormats.Bgra32, null, 0))) return frame;
                var converted = new ColorConvertedBitmap(frame, frame.ColorContexts[0],
                    new ColorContext(PixelFormats.Bgra32), PixelFormats.Bgr24);
                converted.CopyPixels(new Int32Rect(0, 0, 1, 1), new byte[4], 4, 0);
                return converted;
            }
            catch (Exception) { return frame; }
        }

        static Transform Orientation(BitmapFrame frame, string ext)
        {
            // HEIC and RAW decoders already turn the picture the right way up.
            if (ext != "jpg" && ext != "jpeg" && ext != "jfif" && ext != "tif" && ext != "tiff") return null;
            int value = 1;
            try
            {
                var meta = frame.Metadata as BitmapMetadata;
                string query = ext.StartsWith("t") ? "/ifd/{ushort=274}" : "/app1/ifd/{ushort=274}";
                object o = meta == null ? null : meta.GetQuery(query);
                if (o != null) value = System.Convert.ToInt32(o);
            }
            catch (Exception) { }
            switch (value)
            {
                case 2: return new MatrixTransform(-1, 0, 0, 1, 0, 0);
                case 3: return new MatrixTransform(-1, 0, 0, -1, 0, 0);
                case 4: return new MatrixTransform(1, 0, 0, -1, 0, 0);
                case 5: return new MatrixTransform(0, 1, 1, 0, 0, 0);
                case 6: return new MatrixTransform(0, 1, -1, 0, 0, 0);
                case 7: return new MatrixTransform(0, -1, -1, 0, 0, 0);
                case 8: return new MatrixTransform(0, -1, 1, 0, 0, 0);
                default: return null;
            }
        }

        static byte[] Pixels(BitmapSource bgra)
        {
            byte[] p = new byte[bgra.PixelWidth * 4 * bgra.PixelHeight];
            bgra.CopyPixels(p, bgra.PixelWidth * 4, 0);
            return p;
        }

        static bool HasAlpha(BitmapSource bgra)
        {
            byte[] p = Pixels(bgra);
            for (int i = 3; i < p.Length; i += 4) if (p[i] != 255) return true;
            return false;
        }

        /// <summary>Puts transparent pictures on white, for formats without transparency.</summary>
        static BitmapSource Flatten(BitmapSource bgra)
        {
            byte[] p = Pixels(bgra);
            for (int i = 0; i < p.Length; i += 4)
            {
                int a = p[i + 3];
                for (int c = 0; c < 3; c++) p[i + c] = (byte)((p[i + c] * a + 255 * (255 - a) + 127) / 255);
                p[i + 3] = 255;
            }
            var flat = BitmapSource.Create(bgra.PixelWidth, bgra.PixelHeight, 96, 96, PixelFormats.Bgra32, null, p, bgra.PixelWidth * 4);
            return Frozen(new FormatConvertedBitmap(flat, PixelFormats.Bgr24, null, 0));
        }

        static BitmapSource ToIndexed(BitmapSource bgra)
        {
            BitmapSource flat = Flatten(bgra);
            if (!HasAlpha(bgra)) return new FormatConvertedBitmap(flat, PixelFormats.Indexed8, new BitmapPalette(flat, 256), 0);

            // GIF transparency is one palette entry: point every see-through pixel at it.
            var palette = new BitmapPalette(flat, 255);
            var indexed = new FormatConvertedBitmap(flat, PixelFormats.Indexed8, palette, 0);
            int w = bgra.PixelWidth, h = bgra.PixelHeight;
            byte[] index = new byte[w * h], pixels = Pixels(bgra);
            indexed.CopyPixels(index, w, 0);
            List<Color> colors = palette.Colors.ToList();
            for (int i = 0; i < index.Length; i++) if (pixels[i * 4 + 3] < 128) index[i] = (byte)colors.Count;
            colors.Add(Colors.Transparent);
            return BitmapSource.Create(w, h, 96, 96, PixelFormats.Indexed8, new BitmapPalette(colors), index, w);
        }

        static void SaveIcon(BitmapSource image, string output)
        {
            int biggest = Math.Max(image.PixelWidth, image.PixelHeight);
            int[] sizes = new[] { 16, 24, 32, 48, 64, 128, 256 }.Where(s => s == 16 || s <= biggest).ToArray();
            var pictures = new List<byte[]>();
            foreach (int size in sizes)
            {
                double scale = (double)size / biggest;
                double w = image.PixelWidth * scale, h = image.PixelHeight * scale;
                var visual = new DrawingVisual();
                RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.HighQuality);
                using (DrawingContext dc = visual.RenderOpen())
                    dc.DrawImage(image, new Rect((size - w) / 2, (size - h) / 2, w, h));
                var square = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
                square.Render(visual);
                using (var ms = new MemoryStream())
                {
                    var png = new PngBitmapEncoder();
                    png.Frames.Add(BitmapFrame.Create(square));
                    png.Save(ms);
                    pictures.Add(ms.ToArray());
                }
            }
            using (var w = new BinaryWriter(File.Create(output)))
            {
                w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
                int offset = 6 + 16 * sizes.Length;
                for (int i = 0; i < sizes.Length; i++)
                {
                    byte side = (byte)(sizes[i] == 256 ? 0 : sizes[i]);
                    w.Write(side); w.Write(side); w.Write((short)0);
                    w.Write((short)1); w.Write((short)32);
                    w.Write(pictures[i].Length); w.Write(offset);
                    offset += pictures[i].Length;
                }
                foreach (byte[] p in pictures) w.Write(p);
            }
        }

        static void Save(BitmapEncoder encoder, BitmapSource image, string path)
        {
            encoder.Frames.Add(BitmapFrame.Create(image));
            using (FileStream s = File.Create(path)) encoder.Save(s);
        }

        static BitmapSource Frozen(BitmapSource b) { b.Freeze(); return b; }

        // ---------- Audio and video ----------

        /// <summary>Maps quality 1-100 onto an encoder's own range.</summary>
        static int Scale(int quality, int worst, int best)
        {
            return (int)Math.Round(worst + (best - worst) * quality / 100.0);
        }

        static string MediaArgs(string target, int q)
        {
            const string streams = "-map 0:v:0 -map 0:a? ";
            const string even = "-vf \"scale=trunc(iw/2)*2:trunc(ih/2)*2\" -pix_fmt yuv420p ";
            string kbps = Scale(q, 64, 256) + "k";
            switch (target)
            {
                case "mp3": return "-map 0:a:0 -c:a libmp3lame -b:a " + kbps;
                case "wav": return "-map 0:a:0 -c:a pcm_s16le";
                case "flac": return "-map 0:a:0 -c:a flac";
                case "m4a": return "-map 0:a:0 -c:a aac -b:a " + kbps;
                case "ogg": return "-map 0:a:0 -c:a libvorbis -q:a " + Scale(q, 0, 9);
                case "opus": return "-map 0:a:0 -c:a libopus -b:a " + kbps;
                case "mp4":
                case "mov":
                case "mkv":
                    return streams + even + "-c:v libx264 -crf " + Scale(q, 38, 16) + " -c:a aac -b:a " + kbps
                        + (target == "mkv" ? "" : " -movflags +faststart");
                case "webm":
                    return streams + even + "-c:v libvpx-vp9 -row-mt 1 -cpu-used 3 -b:v 0 -crf " + Scale(q, 55, 20) + " -c:a libopus -b:a " + kbps;
                case "avi":
                    return streams + even + "-c:v mpeg4 -q:v " + Scale(q, 20, 2) + " -c:a libmp3lame -b:a " + kbps;
                case "webp":
                    return "-c:v libwebp_anim -loop 0 -quality " + q;
                case "gif":
                    return "-filter_complex \"[0:v:0]fps=12,scale='min(640,iw)':-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse\" -loop 0";
                default: throw new InvalidOperationException("Unknown format " + target);
            }
        }

        void RunFfmpeg(string input, string args, string output, Action<int> progress)
        {
            var info = new ProcessStartInfo(Ffmpeg,
                "-hide_banner -nostdin -y -i \"" + Path.GetFullPath(input) + "\" " + args + " \"" + output + "\"")
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true,
                StandardErrorEncoding = System.Text.Encoding.UTF8
            };
            using (var p = new Process { StartInfo = info })
            {
                lock (gate)
                {
                    if (cancelled) throw new OperationCanceledException();
                    p.Start();
                    running = p;
                }
                string line, last = "", reason = null;
                double total = 0;
                try
                {
                    while ((line = p.StandardError.ReadLine()) != null)
                    {
                        if (line.Trim().Length > 0) last = line.Trim();
                        if (line.Contains("matches no streams")) reason = "This file has no matching audio or video";
                        Match m = Regex.Match(line, @"(Duration: |time=)(\d+):(\d+):(\d+\.?\d*)");
                        if (!m.Success) continue;
                        double t = int.Parse(m.Groups[2].Value) * 3600 + int.Parse(m.Groups[3].Value) * 60
                            + double.Parse(m.Groups[4].Value, CultureInfo.InvariantCulture);
                        if (m.Groups[1].Value[0] == 'D') { if (total == 0) total = t; }
                        else if (total > 0 && progress != null) progress((int)Math.Min(99, t * 100 / total));
                    }
                    p.WaitForExit();
                }
                finally { lock (gate) running = null; }
                if (cancelled) throw new OperationCanceledException();
                if (p.ExitCode != 0) throw new InvalidDataException(reason ?? (last.Length > 0 ? last : "ffmpeg failed"));
            }
        }
    }
}
