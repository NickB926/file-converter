using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;

[assembly: AssemblyTitle("File Converter")]
[assembly: AssemblyProduct("File Converter")]
[assembly: AssemblyVersion("1.1.0.0")]

namespace FileConverter
{
    public class Item : INotifyPropertyChanged
    {
        public string Path { get; private set; }
        public string Name { get; private set; }
        public string Size { get; private set; }
        public string Status { get; private set; }
        public Brush Color { get; private set; }
        public event PropertyChangedEventHandler PropertyChanged;

        public Item(string path)
        {
            Path = path;
            Name = System.IO.Path.GetFileName(path);
            double n = new FileInfo(path).Length;
            string[] units = { "B", "KB", "MB", "GB" };
            int u = 0;
            while (n >= 1024 && u < 3) { n /= 1024; u++; }
            Size = n.ToString(u == 0 ? "0" : "0.#") + " " + units[u];
        }

        public void Set(string status, Brush color)
        {
            Status = status;
            Color = color;
            if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(null));
        }
    }

    public static class App
    {
        [STAThread]
        public static int Main(string[] args)
        {
            if (args.Length > 0 && args[0] == "--to") return CommandLine(args);
            new Application().Run(new Ui(args).Window);
            return 0;
        }

        /// <summary>FileConverter.exe --to png [--out folder] [--quality 90] files...   Exit code = number of failures.</summary>
        static int CommandLine(string[] args)
        {
            var converter = new Converter();
            string target = args.Length > 1 ? args[1].ToLowerInvariant() : "", folder = null;
            int quality = 90, failed = 0;
            for (int i = 2; i < args.Length; i++)
            {
                if (args[i] == "--out" && i + 1 < args.Length) { folder = Path.GetFullPath(args[++i]); continue; }
                if (args[i] == "--quality" && i + 1 < args.Length)
                {
                    int.TryParse(args[++i], out quality);
                    quality = Math.Max(1, Math.Min(100, quality));
                    continue;
                }
                try { Console.WriteLine(converter.Convert(args[i], target, folder, quality, null)); }
                catch (Exception e) { failed++; Console.Error.WriteLine(args[i] + ": " + e.Message); }
            }
            return failed;
        }
    }

    public class Ui
    {
        static readonly Brush Grey = Solid(0x5B, 0x64, 0x72), Blue = Solid(0x24, 0x58, 0xD3),
            Green = Solid(0x1B, 0x7A, 0x3D), Red = Solid(0xB4, 0x23, 0x18);

        public readonly Window Window;
        readonly Converter converter = new Converter();
        readonly ObservableCollection<Item> items = new ObservableCollection<Item>();
        readonly Button add, remove, clear, browse, same, go, open, format;
        readonly Popup formatPopup;
        readonly TextBox formatSearch;
        readonly ListBox formatList;
        readonly ListView files;
        readonly Slider quality;
        readonly TextBox folder;
        readonly TextBlock count, summary, empty;
        readonly ProgressBar progress;
        string outDir, lastResult;
        bool busy, closing;
        string target = "png";
        DateTime popupClosed;

        static Brush Solid(byte r, byte g, byte b)
        {
            var brush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(r, g, b));
            brush.Freeze();
            return brush;
        }

        T Get<T>(string name) where T : class { return (T)Window.FindName(name); }

        public Ui(string[] startFiles)
        {
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("MainWindow.xaml"))
                Window = (Window)XamlReader.Load(s);

            add = Get<Button>("Add"); remove = Get<Button>("Remove"); clear = Get<Button>("Clear");
            browse = Get<Button>("Browse"); same = Get<Button>("SameFolder"); go = Get<Button>("Go"); open = Get<Button>("Open");
            format = Get<Button>("Format"); files = Get<ListView>("Files"); quality = Get<Slider>("Quality");
            folder = Get<TextBox>("Folder"); count = Get<TextBlock>("Count"); summary = Get<TextBlock>("Summary");
            empty = Get<TextBlock>("Empty"); progress = Get<ProgressBar>("Progress");

            formatPopup = Get<Popup>("FormatPopup"); formatSearch = Get<TextBox>("FormatSearch"); formatList = Get<ListBox>("FormatList");

            files.ItemsSource = items;
            AddFormats("Images", Converter.ImageOut);
            AddFormats("Audio", Converter.AudioOut);
            AddFormats("Video", Converter.VideoOut);
            SetUpFormatPicker();
            SetFolder(null);

            if (converter.Ffmpeg == null)
            {
                var note = Get<TextBlock>("Note");
                note.Text = "WebP/AVIF output, audio and video need ffmpeg. Put ffmpeg.exe next to this app and restart it to turn them on.";
                note.Visibility = Visibility.Visible;
            }

            add.Click += delegate { PickFiles(); };
            remove.Click += delegate { RemoveSelected(); };
            clear.Click += delegate { items.Clear(); RefreshAll(); };
            browse.Click += delegate { PickFolder(); };
            same.Click += delegate { SetFolder(null); };
            go.Click += delegate { if (busy) { go.IsEnabled = false; converter.Cancel(); } else Start(); };
            open.Click += delegate { if (lastResult != null) Process.Start("explorer.exe", "/select,\"" + lastResult + "\""); };
            files.SelectionChanged += delegate { UpdateButtons(); };
            files.KeyDown += delegate(object s, KeyEventArgs e) { if (e.Key == Key.Delete && !busy) RemoveSelected(); };
            Window.PreviewDragOver += delegate(object s, DragEventArgs e)
            {
                e.Effects = !busy && e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
                e.Handled = true;
            };
            Window.Drop += delegate(object s, DragEventArgs e)
            {
                var dropped = e.Data.GetData(DataFormats.FileDrop) as string[];
                if (!busy && dropped != null) AddPaths(dropped);
            };
            // Let a running job stop and tidy up before the window goes away.
            Window.Closing += delegate(object s, CancelEventArgs e)
            {
                if (!busy) return;
                e.Cancel = closing = true;
                converter.Cancel();
            };
            AddPaths(startFiles);
        }

        void AddFormats(string heading, string[] formats)
        {
            formatList.Items.Add(new ListBoxItem { Content = heading, IsEnabled = false, FontWeight = FontWeights.SemiBold, Padding = new Thickness(6, 4, 6, 4) });
            foreach (string f in formats)
            {
                var item = new ListBoxItem
                {
                    Content = f.ToUpperInvariant(), Tag = f,
                    IsEnabled = converter.Ffmpeg != null || !Converter.NeedsFfmpeg(f)
                };
                item.PreviewMouseLeftButtonUp += delegate { Choose(item); };
                formatList.Items.Add(item);
            }
        }

        void SetUpFormatPicker()
        {
            Get<TextBlock>("FormatName").Text = target.ToUpperInvariant();
            // Clicking the button while the list is open closes it; that same click must not open it again.
            bool justClosed = false;
            format.PreviewMouseLeftButtonDown += delegate { justClosed = (DateTime.UtcNow - popupClosed).TotalMilliseconds < 200; };
            format.Click += delegate
            {
                if (justClosed) { justClosed = false; return; }
                formatSearch.Text = "";
                FilterFormats();
                formatPopup.IsOpen = true;
            };
            formatPopup.Opened += delegate
            {
                formatSearch.Focus();
                if (formatList.SelectedItem != null) formatList.ScrollIntoView(formatList.SelectedItem);
            };
            formatPopup.Closed += delegate { popupClosed = DateTime.UtcNow; };
            formatSearch.TextChanged += delegate { FilterFormats(); };
            formatSearch.PreviewKeyDown += delegate(object s, KeyEventArgs e)
            {
                if (e.Key == Key.Down) MoveChoice(1);
                else if (e.Key == Key.Up) MoveChoice(-1);
                else if (e.Key == Key.Enter) Choose((ListBoxItem)formatList.SelectedItem);
                else if (e.Key == Key.Escape) { formatPopup.IsOpen = false; format.Focus(); }
                else return;
                e.Handled = true;
            };
        }

        /// <summary>Shows formats matching the search box. A heading such as "audio" matches its whole group.</summary>
        void FilterFormats()
        {
            string q = formatSearch.Text.Trim().TrimStart('.').ToLowerInvariant();
            if (q == "jpeg") q = "jpg";
            if (q == "tif") q = "tiff";
            ListBoxItem heading = null;
            foreach (ListBoxItem i in formatList.Items)
            {
                if (i.Tag == null) { heading = i; i.Visibility = Visibility.Collapsed; continue; }
                bool show = ((string)i.Tag).Contains(q) || ((string)heading.Content).ToLowerInvariant().StartsWith(q);
                i.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
                if (show) heading.Visibility = Visibility.Visible;
            }
            List<ListBoxItem> choices = Choices();
            formatList.SelectedItem = (q == "" ? choices.FirstOrDefault(i => (string)i.Tag == target) : null)
                ?? choices.FirstOrDefault(i => ((string)i.Tag).StartsWith(q)) ?? choices.FirstOrDefault();
            Get<TextBlock>("FormatHint").Visibility = formatSearch.Text == "" ? Visibility.Visible : Visibility.Collapsed;
            Get<TextBlock>("FormatNone").Visibility = formatList.Items.Cast<ListBoxItem>().Any(i => i.Visibility == Visibility.Visible)
                ? Visibility.Collapsed : Visibility.Visible;
        }

        List<ListBoxItem> Choices()
        {
            return formatList.Items.Cast<ListBoxItem>()
                .Where(i => i.Tag != null && i.IsEnabled && i.Visibility == Visibility.Visible).ToList();
        }

        void MoveChoice(int step)
        {
            List<ListBoxItem> choices = Choices();
            if (choices.Count == 0) return;
            int at = choices.IndexOf((ListBoxItem)formatList.SelectedItem) + step;
            formatList.SelectedItem = choices[Math.Max(0, Math.Min(choices.Count - 1, at))];
            formatList.ScrollIntoView(formatList.SelectedItem);
        }

        void Choose(ListBoxItem item)
        {
            if (item == null) return;
            target = (string)item.Tag;
            Get<TextBlock>("FormatName").Text = target.ToUpperInvariant();
            formatPopup.IsOpen = false;
            format.Focus();
            RefreshAll();
        }

        void PickFiles()
        {
            Func<string[], string> mask = list => string.Join(";", list.Select(e => "*." + e));
            string[] all = Converter.ImageIn.Concat(Converter.AudioIn).Concat(Converter.VideoIn).ToArray();
            var dialog = new Microsoft.Win32.OpenFileDialog
            {
                Multiselect = true, Title = "Choose files to convert",
                Filter = "Supported files|" + mask(all) + "|Images|" + mask(Converter.ImageIn) + "|Audio|" + mask(Converter.AudioIn)
                    + "|Video|" + mask(Converter.VideoIn) + "|All files|*.*"
            };
            if (dialog.ShowDialog(Window) == true) AddPaths(dialog.FileNames);
        }

        void PickFolder()
        {
            using (var dialog = new System.Windows.Forms.FolderBrowserDialog { Description = "Save converted files to", SelectedPath = outDir ?? "" })
                if (dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK) SetFolder(dialog.SelectedPath);
        }

        void SetFolder(string path)
        {
            outDir = path;
            folder.Text = path ?? "Same folder as each original file";
            same.IsEnabled = path != null;
        }

        void AddPaths(IEnumerable<string> paths)
        {
            var known = new HashSet<string>(items.Select(i => i.Path), StringComparer.OrdinalIgnoreCase);
            int skipped = 0;
            foreach (string path in paths)
            {
                try
                {
                    // A dropped folder adds the supported files directly inside it.
                    IEnumerable<string> found = Directory.Exists(path)
                        ? Directory.GetFiles(path).Where(f => Converter.KindOf(f) != Kind.Unknown) : new[] { Path.GetFullPath(path) };
                    foreach (string f in found) if (known.Add(f)) items.Add(new Item(f));
                }
                catch (Exception) { skipped++; }
            }
            RefreshAll();
            if (skipped > 0) summary.Text = skipped + " item(s) could not be opened";
        }

        void RemoveSelected()
        {
            foreach (Item i in files.SelectedItems.Cast<Item>().ToList()) items.Remove(i);
            RefreshAll();
        }

        /// <summary>Shows up front which files can become the chosen format.</summary>
        void RefreshAll()
        {
            foreach (Item i in items)
            {
                string why = converter.WhyNot(i.Path, target);
                i.Set(why ?? "Ready", why == null ? Grey : Red);
            }
            progress.Value = 0;
            summary.Text = "";
            UpdateButtons();
        }

        void UpdateButtons()
        {
            empty.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            count.Text = items.Count == 0 ? "" : items.Count + (items.Count == 1 ? " file" : " files");
            add.IsEnabled = format.IsEnabled = quality.IsEnabled = browse.IsEnabled = !busy;
            same.IsEnabled = !busy && outDir != null;
            clear.IsEnabled = !busy && items.Count > 0;
            remove.IsEnabled = !busy && files.SelectedItems.Count > 0;
            go.IsEnabled = busy || items.Any(i => converter.WhyNot(i.Path, target) == null);
            go.Content = busy ? "Cancel" : "Convert";
            open.Visibility = !busy && lastResult != null ? Visibility.Visible : Visibility.Collapsed;
        }

        void Start()
        {
            string target = this.target, dir = outDir;
            int q = (int)quality.Value;
            List<Item> work = items.Where(i => converter.WhyNot(i.Path, target) == null).ToList();
            lastResult = null;
            busy = true;
            converter.Reset();
            foreach (Item i in work) i.Set("Waiting", Grey);
            progress.Maximum = work.Count * 100;
            progress.Value = 0;
            UpdateButtons();

            var thread = new Thread(delegate()
            {
                int done = 0, failed = 0;
                for (int n = 0; n < work.Count; n++)
                {
                    Item item = work[n];
                    int start = n * 100, number = n + 1;
                    if (converter.Cancelled) { Post(() => item.Set("Cancelled", Grey)); continue; }
                    Post(() => { item.Set("Converting...", Blue); summary.Text = "Converting " + number + " of " + work.Count; });
                    try
                    {
                        string result = converter.Convert(item.Path, target, dir, q,
                            pct => Post(() => { item.Set("Converting... " + pct + "%", Blue); progress.Value = start + pct; }));
                        done++;
                        Post(() => { lastResult = result; item.Set("Done: " + Path.GetFileName(result), Green); });
                    }
                    catch (OperationCanceledException) { Post(() => item.Set("Cancelled", Grey)); }
                    catch (Exception e)
                    {
                        failed++;
                        string message = e is OutOfMemoryException || e is OverflowException ? "Image is too large" : e.Message;
                        Post(() => item.Set("Failed: " + message, Red));
                    }
                    Post(() => progress.Value = start + 100);
                }
                Post(() =>
                {
                    busy = false;
                    summary.Text = done + " converted" + (failed > 0 ? ", " + failed + " failed" : "") + (converter.Cancelled ? ", cancelled" : "");
                    UpdateButtons();
                    if (closing) Window.Close();
                });
            });
            thread.SetApartmentState(ApartmentState.STA);
            thread.IsBackground = true;
            thread.Start();
        }

        void Post(Action action) { Window.Dispatcher.BeginInvoke(action); }
    }
}
