using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Automation;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace AgentPet;

/// <summary>Runs the finished app on a real desktop and uses it with the mouse, taking pictures on the way.</summary>
static class Live
{
    delegate bool EachWindow(IntPtr window, IntPtr extra);

    [DllImport("user32.dll")] static extern bool EnumWindows(EachWindow each, IntPtr extra);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out int process);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr extra);
    [DllImport("user32.dll")] static extern void DisableProcessWindowsGhosting();
    [DllImport("user32.dll", EntryPoint = "SetWindowPos")] static extern bool PlaceWindow(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int x, int y, int data, UIntPtr extra);

    static string folder = "";
    static Process app = null!;
    static int failures;

    /// <param name="installed">The finished app's folder.</param>
    /// <param name="demo">demo.py, which can also finish one of the made-up conversations.</param>
    /// <param name="pictures">Where the pictures go.</param>
    public static int Run(string installed, string demo, string pictures)
    {
        folder = pictures;
        Directory.CreateDirectory(folder);
        // Whether this desktop can be used is only looked at. Nothing is pressed, clicked or moved to find out.
        if (!Wait(Proof.Clear, 10) || !Proof.ShowBlank())
        {
            Check(false, $"BLOCKED: a first sign-in page, the Start menu or another window is in the way (in front: {Foreground()}; on top: {Proof.Seen()})");
            Environment.Exit(1);
        }
        Console.WriteLine($"     in front: {Foreground()}");
        app = Process.Start(Path.Combine(installed, "AgentPet.exe"))!;
        try { Use(installed, demo); }
        catch (Exception error) { Check(false, error.ToString()); }
        finally
        {
            Picture("last");
            if (!app.HasExited) app.Kill();
        }
        Console.WriteLine(failures == 0 ? "All live checks passed" : $"{failures} live checks failed");
        return failures;
    }

    static void Use(string installed, string demo)
    {
        var python = Path.Combine(installed, "python", "python.exe");
        Check(Wait(() => Boxes().Count == 1 && Settled(), 20), "the pet appears and takes its place");
        var pet = Boxes()[0];
        var area = Forms.Screen.PrimaryScreen.WorkingArea;
        Console.WriteLine($"     pet at {pet.Left},{pet.Top}, {pet.Width}x{pet.Height}, on {area}");
        Check(pet.Right > area.Right - 60 && pet.Bottom > area.Bottom - 60 && pet.Right <= area.Right && pet.Bottom <= area.Bottom, "it stands in the bottom right corner");
        var tasks = Storage.PathOf("tasks.json");
        Check(Wait(() => File.Exists(tasks), 20), "the bundled collector writes its first snapshot");
        Thread.Sleep(3500);
        Picture("1-pet");
        app.Refresh();
        var busy = app.TotalProcessorTime;
        Thread.Sleep(10_000);
        app.Refresh();
        Console.WriteLine($"     left alone it uses {(app.TotalProcessorTime - busy).TotalSeconds * 10:0.0}% of one core");

        // Pointing.
        var before = GetForegroundWindow();
        // By its handle, so that no other window of the app can stand in for the pet.
        var petWindow = Proof.Pet = Proof.Role("the pet", window => AutomationElement.FromHandle(window).FindFirst(TreeScope.Subtree,
            new PropertyCondition(AutomationElement.AutomationIdProperty, "pet")) != null);
        void PointAtPet() => Move(petWindow, pet.Left + pet.Width * 2 / 5, pet.Top + pet.Height * 3 / 4);
        PointAtPet();
        Check(Wait(() => Boxes().Count == 2, 5), "pointing at the pet opens the panel");
        Proof.StopIfFailed("the panel did not open");
        Thread.Sleep(700);
        Picture("2-panel");
        var panel = Boxes().Last();
        Proof.Panel = Proof.Role("the progress panel", window => Proof.Find(window, "随手记下一个想法…", true) != null);
        Check(panel.Right <= area.Right && panel.Bottom <= area.Bottom && panel.Left >= 0 && panel.Top >= 0, "the panel stays on the screen");
        Check(GetForegroundWindow() == before, "the panel leaves the keyboard where it was");
        // The red circle sits at the top right of the pet.
        Move(petWindow, pet.Left + pet.Width * 83 / 124, pet.Top + pet.Height * 52 / 158);
        Check(Wait(() => Part("升级构建脚本") != null, 3), "pointing at the red circle shows what waits for the user");
        Proof.StopIfFailed("the red circle did not show what it stands for");
        Thread.Sleep(500);
        Picture("3-red-circle");
        Move(Proof.Panel, panel.Left + 150, panel.Top + 300);
        Thread.Sleep(900);
        Check(Boxes().Count == 2, "the panel stays open under the pointer");
        Move(60, 60);
        Check(Wait(() => Boxes().Count == 1, 5), "and closes after the pointer has left");

        // Opening a conversation. A stand-in for the ChatGPT app writes down the link it is given.
        var opened = Path.Combine(Path.GetTempPath(), "agent-pet-link.txt");
        using (var link = Registry.CurrentUser.CreateSubKey(@"Software\Classes\codex"))
        {
            link.SetValue("URL Protocol", "");
            using var command = link.CreateSubKey(@"shell\open\command");
            command.SetValue("", $"cmd.exe /c echo %1>\"{opened}\"");
        }
        PointAtPet();
        Wait(() => Boxes().Count == 2, 5);
        Press("进行中 3");
        Press("GPT 1");
        Press("把登录页改成两栏布局");
        Check(Wait(() => ReadWhenReady(opened).StartsWith("codex://threads/"), 8), "clicking a conversation opens it by its link");

        // Ticking and writing.
        PointAtPet();
        Wait(() => Boxes().Count == 2, 5);
        Press("新回答 5");
        Press("Claude 4");
        Press("标为已读");
        Check(Wait(() => Part("新回答 4") != null, 3), "ticking an answer lowers the yellow number");
        WriteNote("随手记下一个想法…", "在 Windows 上记一笔");
        var thoughts = Storage.PathOf("thoughts.jsonl");
        Check(Wait(() => ReadWhenReady(thoughts).Contains("在 Windows 上记一笔"), 3), "a note is typed and saved");
        Move(60, 60);
        Wait(() => Boxes().Count == 1, 5);

        // A conversation finishes.
        void Answer() => Process.Start(new ProcessStartInfo(python, $"\"{demo}\" \"{Storage.UserFolder}\" finish") { UseShellExecute = false })!.WaitForExit();
        Answer();
        Check(Wait(() => PetName().Contains("进行中 2，新回答 5"), 12), "a finished conversation moves from green to yellow");
        Thread.Sleep(1200);
        Picture("5-finished");
        // The notification waits in the notification center, which belongs to Windows, and no keys are sent there to open it.
        // This is only a picture of the screen as it is, and proves nothing about the notification.
        Thread.Sleep(2500);
        Picture("5-notification");
        // Whether the notification arrived stays open. The test only goes on if nothing got in the way meanwhile.
        Console.WriteLine("     not proven: whether the notification arrived, 5-notification is only a picture");
        Proof.Need(Proof.OnAim(), "something got in the way while the notification was due");

        // Check each visible built-in theme in the installed app, finishing on pixel.
        var bundled = Themes.Bundled(Path.Combine(installed, "skins")).ToList();
        Check(bundled.Select(theme => theme.Id).SequenceEqual(new[] { "pixel", "line", "pencil", "nai", "otto" })
            && bundled.Select(theme => theme.Pets.Count).SequenceEqual(new[] { 24, 9, 9, 1, 1 }),
            "the installed picker has five groups and all 44 pets");
        Check(bundled.Where(theme => theme.Id is "nai" or "otto")
                .All(theme => theme.Pets.Single() is StatusPet { Id: "family" } icons && icons.IsOtto == (theme.Id == "otto")),
            "the installed app includes both status pets");
        foreach (var option in bundled.OrderBy(theme => theme.IsPixel))
        {
            var theme = option.Name;
            var key = option.Id;
            using var sheet = key is "nai" or "otto" ? SheetBehind(pet) : null;
            int[]? chosen = null;
            PointAtPet();
            Thread.Sleep(300);
            Click(0x0008, 0x0010);
            Check(Wait(() => Boxes().Count == 2 && Proof.PickerOpen() && Part(theme) != null, 5), $"a right click opens the picker ({theme})");
            Proof.StopIfFailed("the picker did not open");
            PressInPicker(theme);
            // Both status pets have a saved default. Exercise the initial settings first.
            if (key is "nai" or "otto")
            {
                Check(TakenFromOutside("SSEG") && TakenFromOutside("SSSEEGX") && Unbroken("SSS")
                    && new[] { "EG", "SEG", "SSE", "SSES", "SSEOG", "SSEX", "SSEXG", "SSG", "SSGE", "SSOEG", "SSXEG" }
                        .All(marks => !TakenFromOutside(marks) && !Unbroken(marks)),
                    "only a steady picker that loses the front to an outside process and is then hidden earns another round");
                bool Sound(int[] half) => half[0] == 1 && half[1] > 2; // one cell that keeps still, one that moves
                Check(MayPass(new[] { 1, 3 }, true, Sound) && MayPass(new[] { 1, 1 }, false, Sound) && MayPass(new[] { 0, 0 }, false, Sound)
                    && !MayPass(new[] { 1, 1 }, true, Sound) && !MayPass(new[] { 2, 3 }, false, Sound),
                    "another round never wipes out a half that has already failed");
                var gallery = WaitForGallery(key == "otto");
                chosen = Figure(pet);
                if (CheckPreview(gallery, key == "otto", false))
                {
                    // Same theme, once, from the start. The click must land on the pet, never on the window that took the focus.
                    PointAtPet();
                    Thread.Sleep(300);
                    var petUncovered = Witness.PointerIsOnApp();
                    Proof.Need(petUncovered, "the pointer could not be read or is not on the app, so there was no second right click");
                    if (petUncovered) Click(0x0008, 0x0010);
                    var pickerReopened = petUncovered && Wait(() => Boxes().Count == 2 && Proof.PickerOpen() && Part(theme) != null
                        && GetForegroundWindow() == Windows().Last().Window, 5);
                    Check(pickerReopened, $"a right click reopens the picker after an outside process took the focus ({theme})");
                    Proof.StopIfFailed("the picker did not open again");
                    if (pickerReopened)
                    {
                        PressInPicker(theme);
                        gallery = WaitForGallery(key == "otto");
                        chosen = Figure(pet);
                        CheckPreview(gallery, key == "otto", true);
                    }
                }
                Check(Boxes().Count == 2 && Boxes().Last().Equals(gallery), $"{theme} stayed open throughout sampling");
            }
            else PressInPicker(option.Pets[Math.Min(1, option.Pets.Count - 1)].Name);
            Thread.Sleep(700);
            Picture($"6-{key}-picker");
            var shown = Boxes().Last();
            Check(Boxes().Count > 1 && shown.Top >= area.Top && shown.Bottom <= area.Bottom, $"the whole picker is on the screen ({theme}, {shown.Height} high)");
            Check(File.ReadAllText(Storage.PathOf("look.json")).Contains($"\"{key}\""), $"{theme} is remembered");
            Move(60, 60);
            Click(0x0002, 0x0004);
            Check(Wait(() => Boxes().Count == 1, 5), "clicking elsewhere closes the picker");
            PointAtPet();
            Wait(() => Boxes().Count == 2, 5);
            Thread.Sleep(900);
            Picture($"6-{key}-panel");
            Move(60, 60);
            Wait(() => Boxes().Count == 1, 5);
            if (chosen != null && key == "nai") Laughs(pet, chosen, Answer, PointAtPet);
            if (chosen != null && key == "otto") OttoReply(pet, chosen, Answer, PointAtPet);
        }

        // A screen that shrinks. The pet is pushed out of view first, as if that part of the screen had gone.
        Proof.Need(Proof.Owned(petWindow), "the pet's window is no longer the app's, so it was not moved off the screen");
        Native.Move(petWindow, area.Right + 500, area.Bottom + 500);
        Proof.ScreenChanged(area.Width, area.Height);
        Check(Wait(() => Proof.Sure(() => Windows()[0].Window == petWindow && Boxes()[0].Right <= area.Right && Boxes()[0].Bottom <= area.Bottom), 5), "the pet comes back when its part of the screen goes away");
        Proof.StopIfFailed("the pet did not come back to the screen");
        Native.Move(petWindow, pet.Left, pet.Top);
        Thread.Sleep(300);

        // Dragging.
        PointAtPet();
        Thread.Sleep(400);
        Proof.Need(Proof.OnAim(), "the pointer is not on the pet, so it was not dragged");
        Hold(0x0002, 0x0004, () =>
        {
            // Nothing moves before the pet really has the mouse. It has to keep it in every step and after the last one.
            if (!Wait(Proof.Captured, 1)) return false;
            for (var step = 1; step <= 20; step++)
            {
                if (!Proof.Captured() || !Shift(pet.Left + pet.Width * 2 / 5 - 25 * step, pet.Top + pet.Height * 3 / 4 - 12 * step, Proof.Captured)) return false;
                Thread.Sleep(20);
            }
            return Proof.Captured();
        }, "the pet did not have the mouse all the way");
        Thread.Sleep(900);
        var moved = Boxes()[0];
        Check(Math.Abs(moved.Left - pet.Left + 500) < 40 && Math.Abs(moved.Top - pet.Top + 240) < 40, $"the pet can be dragged, now at {moved.Left},{moved.Top}");
        Picture("7-dragged");

        var collectors = Process.GetProcessesByName("python").Where(process => process.StartTime > app.StartTime).ToList();
        app.Refresh();
        Console.WriteLine($"     app uses {app.WorkingSet64 >> 20} MB and {app.TotalProcessorTime.TotalSeconds:0.0} s of CPU in {(DateTime.Now - app.StartTime).TotalSeconds:0} s");
        app.Kill();
        Check(collectors.Count == 1 && Wait(() => collectors.All(process => process.HasExited), 8), "the collector ends with the app");
    }

    // The first click starts GIF decoding and can resize the previous 432-DIP grid.
    // A fixed delay can leave us measuring the old grid (or even the desktop pet).
    static Native.Box WaitForGallery(bool otto)
    {
        string[] names = otto ? ["说的道理", "吹唢呐", "滚木", "栗子头"]
                              : ["奶龙敲键盘", "奶龙举双爪", "捧腹奶蛙", "绿眼奶蛋"];
        Native.Box previous = default;
        bool Ready()
        {
            var boxes = Boxes();
            if (boxes.Count != 2) return false;
            var box = boxes.Last();
            if (Math.Abs(box.Height - box.Width * 260.0 / 536) > 3) return false;
            var left = box.Left;
            foreach (var name in names)
            {
                var cell = BoundsOf(name);
                if (cell.IsEmpty || cell.Left < left || cell.Right > box.Right || cell.Bottom > box.Bottom
                    || cell.Top > box.Top + box.Height * 0.6 || cell.Bottom < box.Top + box.Height * 0.8) return false;
                left = (int)cell.Right;
            }
            var stable = previous.Equals(box);
            previous = box;
            return stable;
        }
        // Take the initial desktop sample well before a mistaken 3-second reply could finish.
        if (!Wait(Ready, 1.5)) throw new InvalidOperationException("The four-picture picker did not settle: " + Foreground());
        return previous;
    }

    /// <summary>Sample the GIFs and OTTO stills twice, separated by more than the short answer reaction.</summary>
    static bool CheckPreview(Native.Box picker, bool otto, bool again)
    {
        const int columns = 4;
        var cells = Enumerable.Range(0, otto ? 4 : 3).Select(index => new Rectangle(
            picker.Left + picker.Width * (2 * index + 1) / (2 * columns) - picker.Width * 3 / 40, picker.Top + picker.Height / 2,
            picker.Width * 3 / 20, picker.Height * 3 / 8)).ToArray();
        using var witness = new Witness(picker);
        (int[], bool) Frames()
        {
            var pictures = cells.Select(_ => new List<int[]>()).ToArray();
            var watch = Stopwatch.StartNew();
            int[] Counts() => pictures.Select(group => group.Count).ToArray();
            var kept = Counts();
            do
            {
                if (!witness.Look()) break;
                for (var i = 0; i < cells.Length; i++) AddFrame(pictures[i], ScreenPixels(cells[i]));
                // If the picker lost the front meanwhile, these pictures may show another window and do not count.
                if (!witness.Look()) break;
                kept = Counts();
                Thread.Sleep(45);
            } while (watch.ElapsedMilliseconds < 2300);
            return (kept, watch.ElapsedMilliseconds >= 2300);
        }
        var (first, firstFull) = Frames();
        for (var pauseClock = Stopwatch.StartNew(); pauseClock.ElapsedMilliseconds < 950 && witness.Look();) Thread.Sleep(45);
        var (later, laterFull) = Frames();
        var unbroken = witness.Look();
        // An outside process took the front from a picker that was still in place: does the app hide it now?
        Wait(() => witness.Marks.Last() != 'E', 1);
        Console.WriteLine($"  {(otto ? "otto" : "nai")} frames {string.Join(",", first)} (full: {firstFull}) then {string.Join(",", later)} (full: {laterFull}), picker {witness.Marks}");
        var animated = System.Windows.SystemParameters.ClientAreaAnimation;
        bool Valid(int[] counts) => counts.Select((count, index) =>
            animated && (!otto || index == 0) ? count >= 3 : count == 1).All(value => value);
        // Another round never wipes out a half that has already failed.
        if (!unbroken && !again && TakenFromOutside(witness.Marks)
            && MayPass(first, firstFull, Valid) && MayPass(later, laterFull, Valid)) return true;
        Check(Valid(first) && Valid(later),
            $"{(otto ? "OTTO" : "奶龙")} preview frames before/after 3 s: {string.Join("/", first)}, {string.Join("/", later)}");
        Check(unbroken, $"one and the same picker stayed open, in front and in place, the pause included ({(otto ? "otto" : "nai")})");
        return false;
    }

    // One round's marks, in order: S the picker itself in front, E an outside process in front, O our own or an unknown
    // window in front, G picker hidden, X picker moved, destroyed or not provable. The first mark after S is only E if the
    // picker was still in place at that moment. Another round takes steady S, then E, then G.
    static bool TakenFromOutside(string marks) =>
        System.Text.RegularExpressions.Regex.IsMatch(marks, "^SS+E+G");

    // The picker itself was in front and in place at every look, the pause included.
    static bool Unbroken(string marks) => marks.All(mark => mark == 'S');

    // Is this half not lost yet? A full one has to be valid. An unfinished one must still be able to become valid with more
    // frames (99 stands for plenty): a cell that has to keep still and has already changed never can.
    static bool MayPass(int[] half, bool full, Func<int[], bool> valid) => full
        ? valid(half)
        : Enumerable.Range(0, 1 << half.Length).Any(more =>
            valid(half.Select((count, cell) => (more >> cell & 1) == 0 ? Math.Max(count, 1) : 99).ToArray()));

    // Watches one picker window while it is sampled. The app hides the picker within moments of losing the front, so this
    // runs on a thread of its own and checks each event on the spot. It only listens and logs, and never touches a window.
    sealed class Witness : IDisposable
    {
        delegate void WinEvent(IntPtr hook, uint kind, IntPtr window, int item, int child, uint thread, uint time);

        [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint first, uint last, IntPtr module, WinEvent call, int process, uint thread, uint flags);
        [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);
        [DllImport("user32.dll")] static extern bool PeekMessage([Out] byte[] message, IntPtr window, uint first, uint last, uint remove);
        [DllImport("user32.dll")] static extern IntPtr DispatchMessage(byte[] message);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, [Out] int[] edges);
        [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
        [DllImport("user32.dll")] static extern uint MsgWaitForMultipleObjects(uint count, IntPtr handles, bool all, uint milliseconds, uint wake);

        static readonly int Me = Process.GetCurrentProcess().Id;
        readonly Stopwatch clock = Stopwatch.StartNew();
        readonly byte[] message = new byte[64];
        readonly int[] place = new int[4];
        readonly IntPtr picker;
        readonly WinEvent call; // kept alive for the hooks
        readonly Thread listener;
        readonly object gate = new();
        volatile bool over;
        string last = "";

        public string Marks { get; private set; } = "";

        public Witness(Native.Box box)
        {
            picker = Windows().FirstOrDefault(item => item.Box.Equals(box)).Window;
            // Measured against the frame that is sampled, never against a later reading. The first reading must match it, too.
            place = new[] { box.Left, box.Top, box.Right, box.Bottom };
            var edges = new int[4];
            if (!GetWindowRect(picker, edges) || !edges.SequenceEqual(place))
                Note('X', $"picker {Name(picker)} at {string.Join(",", edges)} instead of {string.Join(",", place)}");
            call = Heard;
            listener = new Thread(Listen) { IsBackground = true };
            listener.Start();
        }

        // False, for the rest of the round, once anything but the picker itself was in front or the picker was not in place.
        public bool Look()
        {
            lock (gate)
            {
                if (Unbroken(Marks)) See(GetForegroundWindow());
                return Unbroken(Marks);
            }
        }

        // The front is known before the picker is checked, so a picker still in place here was in place when it lost the front.
        // One that is not is X at once, and no later event can change that.
        void See(IntPtr front)
        {
            var visible = Owner(picker) == app.Id && IsWindowVisible(picker);
            var edges = new int[4];
            var read = GetWindowRect(picker, edges);
            Note(visible && read && edges.SequenceEqual(place) ? Front(front) : 'X',
                $"front {Name(front)}, picker {Name(picker)} {(visible ? "visible" : "hidden")} at {string.Join(",", edges)}");
        }

        // Is the pointer on the app itself, not on something that covers it?
        public static bool PointerIsOnApp() => GetCursorPos(out var point) && Owner(WindowFromPoint(point)) == app.Id;

        public void Dispose()
        {
            over = true;
            listener.Join();
        }

        // Windows delivers the events in the order they happened, to the thread that set the hooks and reads its messages.
        void Listen()
        {
            var hooks = new[]
            {
                SetWinEventHook(0x0003, 0x0003, IntPtr.Zero, call, 0, 0, 0),
                SetWinEventHook(0x8001, 0x8003, IntPtr.Zero, call, app.Id, 0, 0)
            };
            if (hooks.Contains(IntPtr.Zero)) lock (gate) Note('X', "events cannot be heard");
            while (!over)
            {
                MsgWaitForMultipleObjects(0, IntPtr.Zero, false, 20, 0x04FF);
                while (PeekMessage(message, IntPtr.Zero, 0, 0, 1)) DispatchMessage(message);
            }
            foreach (var hook in hooks) UnhookWinEvent(hook);
        }

        void Heard(IntPtr hook, uint kind, IntPtr window, int item, int child, uint thread, uint time)
        {
            lock (gate)
            {
                if (kind == 0x0003 && Unbroken(Marks)) See(window);
                else if (kind == 0x0003) Note(Front(window), $"front became {Name(window)}");
                else if (kind != 0x8002 && window == picker && item == 0)
                    Note(kind == 0x8003 ? 'G' : 'X', kind == 0x8003 ? "picker was hidden" : "picker was destroyed");
            }
        }

        void Note(char mark, string text)
        {
            Marks += mark;
            if (text != last) Console.WriteLine($"  {clock.ElapsedMilliseconds,6} ms {mark} {text}");
            last = text;
        }

        char Front(IntPtr window)
        {
            var owner = Owner(window);
            return window == picker ? 'S' : owner != 0 && owner != app.Id && owner != Me ? 'E' : 'O';
        }

        static int Owner(IntPtr window) => GetWindowThreadProcessId(window, out var owner) == 0 ? 0 : owner;

        static string Name(IntPtr window) => $"0x{window.ToInt64():X} pid {Owner(window)}";
    }

    static void OttoReply(Native.Box pet, int[] chosen, Action answer, Action pointAtPet)
    {
        var attention = new List<int[]> { chosen };
        Check(Matches(attention, Figure(pet)), "OTTO keeps the same attention picture after leaving the picker");
        answer();
        var (seconds, pictures) = Watch(() => Figure(pet), attention, 15);
        Check(seconds is > 2.5 and < 3.8 && pictures == 1,
            $"OTTO displays a single still for a new answer for {seconds:0.00} s");
        Check(PetName().Contains("新回答 1") && Matches(attention, Figure(pet)) && Watch(() => Figure(pet), attention, 7).Seconds == 0,
            "the unread answer stays counted without replacing attention or repeating the OTTO reaction");

        // Clear just the demo requests, leaving running tasks and the old unread answer untouched.
        FinishLane(Lane.Attention, pointAtPet);
        Check(Wait(() => PetName().Contains("进行中 2，新回答 1，需要处理 0"), 3), "clearing the requests leaves only work and an old answer");
        var idle = Baseline(() => Figure(pet));
        Check(!Matches(idle, chosen) && (System.Windows.SystemParameters.ClientAreaAnimation ? idle.Count >= 3 : idle.Count == 1),
            $"OTTO resumes its normal desktop picture with Windows motion preferences, {idle.Count} distinct pictures");
        Picture("9-otto-quiet");

        // With work still running, OTTO uses whichever normal picture is chosen.
        pointAtPet();
        Thread.Sleep(300);
        Click(0x0008, 0x0010);
        PressInPicker("吹唢呐");
        var suona = Figure(pet);
        PressInPicker("栗子头");
        var chestnut = Figure(pet);
        Check(!Matches(idle, suona) && Differ(suona, chestnut), "choosing either OTTO still changes the running pet");
        Picture("9-otto-chestnut");
        PressInPicker("奶龙");
        var typing = Figure(pet);
        PressInPicker("绿眼奶蛋");
        var egg = Figure(pet);
        PressInPicker("捧腹奶蛙");
        Check(PetName().Contains("进行中 2，新回答 1，需要处理 0") && Differ(typing, egg) && Differ(egg, Figure(pet)),
            "choosing the highlighted egg, then the laugh, changes the desktop immediately with work still running");
        var saved = File.ReadAllText(Storage.PathOf("look.json"));
        Check(saved.Contains("\"answers\"") && saved.Contains("\"chestnut\""), "both status defaults are saved independently");
        Picture("9-nai-laugh-default");
        Move(60, 60);
        Click(0x0002, 0x0004);
        Check(Wait(() => Boxes().Count == 1, 5), "the picker closes after changing both defaults");
        FinishLane(Lane.Running, pointAtPet);
        Check(Wait(() => PetName().Contains("进行中 0，新回答 1，需要处理 0"), 3),
            "the chosen laugh is now the idle picture, with no new notification");
        Thread.Sleep(3300);
        var laughing = Baseline(() => Figure(pet));
        Check(System.Windows.SystemParameters.ClientAreaAnimation ? laughing.Count >= 3 : laughing.Count == 1,
            $"the chosen laugh still respects Windows motion preferences after 3 s, {laughing.Count} distinct pictures");
        Picture("9-nai-idle");
    }

    static void FinishLane(Lane lane, Action pointAtPet)
    {
        var tasks = new TaskStore();
        tasks.Reload();
        var overview = new Overview(tasks.Tasks, new Handled(), new ReadAnswers());
        pointAtPet();
        Press($"{Lanes.Title(lane)} {overview.Count(lane)}");
        foreach (var category in Sources.All)
        {
            var count = overview.Count(lane, category);
            if (count == 0) continue;
            Press($"{Sources.Title(category)} {count}");
            for (var i = 0; i < count; i++) Press("标为已处理");
        }
        Move(60, 60);
        Check(Wait(() => Boxes().Count == 1, 5), "the task panel closes");
    }

    /// <summary>With the original quiet picture, the pet laughs for three seconds at a new answer.</summary>
    static void Laughs(Native.Box pet, int[] chosen, Action answer, Action pointAtPet)
    {
        // Only read here. Where Windows has its animation effects off, the still picture stands in for the GIF.
        var animated = System.Windows.SystemParameters.ClientAreaAnimation;
        Console.WriteLine($"     Windows animation effects are {(animated ? "on" : "off")}");
        var attention = Baseline(() => Figure(pet));
        var name = PetName();
        var samePose = Matches(attention, chosen);
        Check(name.Contains("新回答 5") && samePose && (animated ? attention.Count >= 3 : attention.Count == 1),
            $"choosing 奶龙 with five old answers shows attention without replaying them, {attention.Count} distinct pictures, initial match {samePose}, {name}");

        answer();
        var (seconds, pictures) = Watch(() => Figure(pet), attention, 15);
        Check(seconds is > 2.5 and < 3.8, $"a newer answer in the same conversation makes it laugh for {seconds:0.00} s");
        Check(animated ? pictures >= 3 : pictures == 1, $"the desktop respects animation preferences, {pictures} distinct reaction pictures");
        Check(PetName().Contains("新回答 5") && Wait(() => Matches(attention, Figure(pet)), 1),
            "attention resumes by itself with five answers still unread");
        Check(Watch(() => Figure(pet), attention, 7).Seconds == 0, "and the next polls do not repeat the laugh");

        pointAtPet();
        Check(Wait(() => Part("换皮肤和主题") != null, 5), "the cleared header still provides an accessible picker action");
        // Read everything, and wait for one more answer with the panel open on its lane.
        Press("新回答 5");
        Press("Claude 4");
        Press("全部已读");
        Press("GPT 1");
        Press("标为已读");
        Press("Claude 0");
        Check(Wait(() => Part("新回答 0") != null, 3), "every answer can be read from the panel");
        var watch = Task.Run(() => Watch(() => Figure(pet), attention, 20));
        answer();
        Check(Wait(() => Part("标为已读") != null, 15), "the next answer appears in the open panel");
        Picture("8-laugh");
        Press("标为已读");
        var cut = watch.Result.Seconds;
        Check(cut is > 0 and < 2.5 && Part("新回答 0") != null, $"reading it ends the laugh early, after {cut:0.00} s");
        Check(Wait(() => Matches(attention, Figure(pet)), 1), "and the attention pose is back again");
        Picture("8-read");
        Move(60, 60);
        Wait(() => Boxes().Count == 1, 5);
    }

    /// <summary>A plain sheet right behind the pet and in front of everything else, because other windows come and go on this desktop.</summary>
    static Forms.Form SheetBehind(Native.Box pet)
    {
        DisableProcessWindowsGhosting();
        var sheet = new Forms.Form
        {
            FormBorderStyle = Forms.FormBorderStyle.None, StartPosition = Forms.FormStartPosition.Manual, ShowInTaskbar = false,
            TopMost = true, Enabled = false, BackColor = Color.White, Bounds = new Rectangle(pet.Left, pet.Top, pet.Width, pet.Height)
        };
        sheet.Show();
        // Both are always on top, and the one raised last is in front. This moves nothing and leaves the keyboard alone.
        SetWindowPos(Windows()[0].Window, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
        Forms.Application.DoEvents();
        Thread.Sleep(500);
        Check((Figure(pet)[0] & 0xFFFFFF) == 0xFFFFFF, "a plain sheet lies behind the pet");
        return sheet;
    }

    // Attention is itself a 2.16-second loop. Learn more than two cycles of the
    // actual scaled screen pixels so returning at any point in the loop counts.
    static List<int[]> Baseline(Func<int[]> sample)
    {
        var frames = new List<int[]>();
        var clock = Stopwatch.StartNew();
        do
        {
            AddFrame(frames, sample());
            Thread.Sleep(19);
        } while (clock.ElapsedMilliseconds < 5200);
        return frames;
    }

    static bool Matches(List<int[]> frames, int[] picture) => frames.Any(other => !Differ(other, picture));

    static void AddFrame(List<int[]> frames, int[] picture)
    {
        if (!Matches(frames, picture)) frames.Add(picture);
    }

    static (double Seconds, int Pictures) Watch(Func<int[]> sample, List<int[]> baseline, double patience)
    {
        var clock = Stopwatch.StartNew();
        var pictures = new List<int[]>();
        double start = 0;
        while (true)
        {
            var shown = sample();
            var now = clock.Elapsed.TotalSeconds;
            if (Matches(baseline, shown))
            {
                // Ignore an isolated missed 80 ms frame in the reference loop.
                if (pictures.Count > 0 && now - start >= 0.15) return (now - start, pictures.Count);
                pictures.Clear();
                if (now > patience) return (0, 0);
            }
            else
            {
                if (pictures.Count == 0) start = now;
                AddFrame(pictures, shown);
                if (now - start >= 6) return (now - start, pictures.Count);
            }
            Thread.Sleep(20);
        }
    }

    /// <summary>What the screen shows of the pet below its circles.</summary>
    static int[] Figure(Native.Box pet)
    {
        var circles = pet.Height * 60 / 158;
        return ScreenPixels(new Rectangle(pet.Left, pet.Top + circles, pet.Width, pet.Height - circles));
    }

    static int[] ScreenPixels(Rectangle region)
    {
        using var picture = new Bitmap(region.Width, region.Height, PixelFormat.Format32bppRgb);
        using (var canvas = Graphics.FromImage(picture)) canvas.CopyFromScreen(region.Location, System.Drawing.Point.Empty, picture.Size);
        var data = picture.LockBits(new Rectangle(System.Drawing.Point.Empty, picture.Size), ImageLockMode.ReadOnly, picture.PixelFormat);
        var pixels = new int[data.Stride / 4 * data.Height];
        Marshal.Copy(data.Scan0, pixels, 0, pixels.Length);
        picture.UnlockBits(data);
        return pixels;
    }

    // Stop comparing as soon as more than two percent of pixels differ.
    static bool Differ(int[] one, int[] other)
    {
        var left = one.Length / 50;
        for (var i = 0; i < one.Length; i++)
            if (((one[i] ^ other[i]) & 0xF0F0F0) != 0 && --left < 0) return true;
        return false;
    }

    /// <summary>The app's visible windows, the pet first.</summary>
    static List<(IntPtr Window, Native.Box Box)> Windows()
    {
        var found = new List<(IntPtr, Native.Box)>();
        EnumWindows((window, _) =>
        {
            GetWindowThreadProcessId(window, out var owner);
            if (owner == app.Id && IsWindowVisible(window) && Native.GetWindowRect(window, out var box) && box.Width > 50 && box.Height > 50) found.Add((window, box));
            return true;
        }, IntPtr.Zero);
        return found.OrderBy(window => window.Item2.Width).ToList();
    }

    /// <summary>The program whose window has the keyboard.</summary>
    static string Foreground()
    {
        GetWindowThreadProcessId(GetForegroundWindow(), out var owner);
        return owner == 0 ? "" : Process.GetProcessById(owner).ProcessName;
    }

    static List<Native.Box> Boxes() => Windows().Select(window => window.Box).ToList();

    /// <summary>The window has stopped moving.</summary>
    static bool Settled()
    {
        var first = Boxes()[0];
        Thread.Sleep(400);
        return Boxes().FirstOrDefault().Equals(first);
    }

    static string PetName() => AutomationElement.FromHandle(Windows()[0].Window).FindFirst(TreeScope.Descendants,
        new PropertyCondition(AutomationElement.AutomationIdProperty, "pet"))?.Current.Name ?? "";

    /// <summary>A part of the panel or picker by the name a screen reader gives it.</summary>
    static AutomationElement? Part(string name)
    {
        var windows = Windows();
        return windows.Count < 2 ? null : AutomationElement.FromHandle(windows.Last().Window).FindFirst(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.NameProperty, name));
    }

    // Reloading a lane may replace its buttons during a UI Automation query.
    // Resolve the target and its coordinates together, while it is still on screen.
    static System.Windows.Rect BoundsOf(string name)
    {
        try { return Part(name)?.Current.BoundingRectangle ?? System.Windows.Rect.Empty; }
        catch (ElementNotAvailableException) { return System.Windows.Rect.Empty; }
    }

    static void Press(string name, bool edit = false, bool inPicker = false)
    {
        var place = System.Windows.Rect.Empty;
        var window = IntPtr.Zero;
        AutomationElement? control = null;
        // The caller says which window it means. Nothing is looked for in any other.
        if (!Wait(() => Proof.Sure(() =>
        {
            window = inPicker ? Proof.Picker() : Proof.Panel;
            control = Proof.Find(window, name, edit);
            place = control?.Current.BoundingRectangle ?? System.Windows.Rect.Empty;
            return !place.IsEmpty && place.Width > 0 && place.Height > 0;
        }), 3))
        {
            Check(false, $"there is something called {name}");
            Picture("missing-" + failures);
            Proof.Need(false, $"there is nothing called {name} to press");
        }
        var y = (int)(place.Top + place.Height / 2);
        // A hint may lie over the middle of a text box, and it is not the box. Then a spot beside it has to do.
        var x = new[] { place.Left + place.Width / 2, place.Left + 4, place.Right - 5 }.Select(spot => (int)spot)
            .FirstOrDefault(spot => !edit || Proof.Shows(window, control, new Point(spot, y)));
        Move(window, x, y, control);
        Click(0x0002, 0x0004);
        Thread.Sleep(350);
    }

    // For the picker's buttons. Press alone means the panel. Neither looks into the other window.
    static void PressInPicker(string name) => Press(name, inPicker: true);

    static void Check(bool passed, string what)
    {
        Console.WriteLine($"{(passed ? "ok  " : "FAIL")} {what}");
        if (!passed) failures++;
    }

    // A newly created file can still be locked by the process writing it.
    // Let Wait poll again until the expected text is readable.
    static string ReadWhenReady(string path)
    {
        try { return File.ReadAllText(path); }
        catch (FileNotFoundException) { return ""; }
        catch (IOException error) when ((error.HResult & 0xffff) == 32) { return ""; }
    }

    static bool Wait(Func<bool> condition, double seconds)
    {
        for (var end = DateTime.Now.AddSeconds(seconds); DateTime.Now < end; Thread.Sleep(100))
            if (condition()) return true;
        return condition();
    }

    // Without a window, the pointer goes to the test's own blank corner around (60, 60), and nowhere else.
    static void Move(int x, int y) => Move(Proof.Blank, x, y);

    static void Move(IntPtr window, int x, int y, AutomationElement? control = null)
    {
        Proof.Aim(window, x, y, control);
        Proof.Need(Shift(x, y, Proof.OnAim) && Proof.OnAim(), "the pointer could not be put there or did not stay there");
    }

    // Not even the tiny movement follows if the pointer could not be set or is not where it has to be.
    static bool Shift(int x, int y, Func<bool> there)
    {
        Proof.Spot = new Point(x, y);
        if (!SetCursorPos(x, y) || !there()) return false;
        // A tiny real movement, so windows notice the pointer.
        mouse_event(0x0001, 1, 0, 0, UIntPtr.Zero);
        return true;
    }

    static void Click(uint down, uint up)
    {
        Thread.Sleep(150);
        Proof.Need(Proof.OnAim(), "what should be clicked is no longer under the pointer, so nothing was pressed");
        Hold(down, up, () => { Thread.Sleep(60); return Proof.Holds(); }, "what was clicked went away under the pressed button");
    }

    // Whatever happens while a button is down, it comes up again, once. What was lost or went wrong meanwhile then ends the test.
    static void Hold(uint down, uint up, Func<bool> during, string lost)
    {
        var kept = false;
        mouse_event(down, 0, 0, 0, UIntPtr.Zero);
        try { kept = during(); }
        catch (Exception error) { lost += $" ({error.GetType().Name}: {error.Message})"; }
        finally { mouse_event(up, 0, 0, 0, UIntPtr.Zero); }
        Proof.Need(kept, lost + ", so the button was only released");
    }

    // Only the app's windows and the test's own are ever put on top.
    static bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags)
    {
        var owner = Proof.Owner(window);
        Proof.Need(owner == Process.GetCurrentProcess().Id || owner == app.Id, "the window to put on top is neither the app's nor the test's own");
        return PlaceWindow(window, after, x, y, width, height, flags);
    }

    // Pastes a note into its edit box and sends it. Every step, the clipboard included, needs proof of its own.
    static void WriteNote(string name, string text)
    {
        Press(name, true);
        Proof.Need(Wait(Proof.Typing, 3), $"the keyboard is not in {name}, so nothing was copied or typed");
        Proof.Need(Proof.Sure(() => { Forms.Clipboard.SetText(text); return Forms.Clipboard.GetText() == text; }) && Proof.Typing(),
            $"the clipboard does not hold the note or the keyboard left {name}, so nothing was pasted");
        Forms.SendKeys.SendWait("^v");
        Thread.Sleep(300);
        Picture("4-note");
        Proof.Need(Proof.Typing(), $"the keyboard left {name}, so Enter was not pressed");
        Forms.SendKeys.SendWait("{ENTER}");
    }

    // No proof, no input. What the test points at, presses or types into is looked at here first, and anything unclear ends
    // the whole test as a failure. Looking itself moves, presses and changes nothing.
    static class Proof
    {
        [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint kind);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, System.Text.StringBuilder name, int size);
        [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref Input input);

        struct Input
        {
            public int Size, Flags;
            public IntPtr Active, Focus, Capture, Menu, Moving, Caret;
            public int Left, Top, Right, Bottom;
        }

        // The test's own blank corner around (60, 60). The pointer rests there, and a click outside the app lands there.
        public static IntPtr Blank;

        // The app's pet and its panel, kept from when they were first seen. All of its windows have the same title.
        public static IntPtr Pet, Panel;

        // What the next input is meant for: this spot in this window and, if there is one, this very control.
        public static Point Spot;
        static IntPtr window;
        static AutomationElement? control;
        static int failed; // how many checks had failed by then

        public static void Need(bool proven, string why)
        {
            if (proven) return;
            var seen = "nothing could be read";
            Sure(() =>
            {
                var there = TopAt(Spot);
                seen = $"in front: {Foreground()}; at {Spot.X},{Spot.Y}: window 0x{there.ToInt64():X} of process {Owner(there)}";
                return true;
            });
            throw new InvalidOperationException($"BLOCKED: {why} ({seen})");
        }

        // What was checked since the last thing the test did has to hold before it does another.
        public static void StopIfFailed(string why) => Need(failures == failed, why + ", so nothing more was sent");

        // Whose is this window now? Its number may have passed to another process.
        public static int Owner(IntPtr window) => GetWindowThreadProcessId(window, out var owner) == 0 ? 0 : owner;

        public static bool Owned(IntPtr window) => IsWindowVisible(window)
            && Owner(window) == (window == Blank ? Process.GetCurrentProcess().Id : app.Id);

        // The one window of the app that has this in it. None, or more than one, proves nothing.
        public static IntPtr Role(string what, Func<IntPtr, bool> has)
        {
            var found = new List<IntPtr>();
            Need(Wait(() => Sure(() => (found = Windows().Select(item => item.Window).Where(has).ToList()).Count == 1), 3),
                $"the app has no window, or more than one, that is {what}");
            return found[0];
        }

        // The picker is the app's window in front that is neither of the two. It takes the focus, which the panel does not.
        public static IntPtr Picker() => Windows().Select(item => item.Window)
            .FirstOrDefault(item => item != Pet && item != Panel && item == GetForegroundWindow());

        // Is it open, and is it the last window, the one Part looks into? The panel may have parts of the same name.
        public static bool PickerOpen() => Picker() is var picker && Owned(picker) && picker == Windows().LastOrDefault().Window;

        // Tells the app's own windows that the screen has changed, the hidden one through which SystemEvents hears of it included.
        // While Windows goes through them, they are only written down. Whatever may throw comes after that.
        public static void ScreenChanged(int width, int height)
        {
            failed = failures;
            var all = new List<IntPtr>();
            EnumWindows((window, _) => { all.Add(window); return true; }, IntPtr.Zero);
            foreach (var window in all)
            {
                Need(Owned(Pet), "the pet's window is no longer the app's, so no change of the screen was announced");
                if (Owner(window) == app.Id) PostMessage(window, 0x007E, new IntPtr(32), new IntPtr(width | height << 16));
            }
        }

        // Can this desktop still be used? The Start menu, which Windows 11 opens for a new user, takes the first click, and a first
        // sign-in page may cover all of it.
        public static bool Usable() => Foreground() is var front && !front.Contains("StartMenu") && !front.Contains("SearchHost")
            && Tops().Any(name => name is "Progman" or "WorkerW");

        // Before the app starts, nothing may be in doubt: something is in front, and all nine points show the desktop, the taskbar
        // or a console. A first sign-in page that leaves some of the desktop free is still in the way.
        public static bool Clear() => Sure(() => Foreground() != "" && Usable() && Tops().All(name =>
            name is "Progman" or "WorkerW" or "Shell_TrayWnd" or "ConsoleWindowClass" or "CASCADIA_HOSTING_WINDOW_CLASS"));

        public static string Seen() => string.Join(", ", Tops().Distinct());

        // What lies on top at nine points all over the screen, by the class of its window.
        static IEnumerable<string> Tops()
        {
            var screen = Forms.Screen.PrimaryScreen.Bounds;
            return Enumerable.Range(0, 9).Select(n =>
            {
                var name = new System.Text.StringBuilder(64);
                GetClassName(TopAt(new Point(screen.Left + screen.Width * (n % 3 * 2 + 1) / 6, screen.Top + screen.Height * (n / 3 * 2 + 1) / 6)), name, 64);
                return name.ToString();
            });
        }

        public static bool ShowBlank()
        {
            var thread = new Thread(() =>
            {
                using var form = new Forms.Form { FormBorderStyle = Forms.FormBorderStyle.None, ShowInTaskbar = false };
                SetWindowPos(form.Handle, new IntPtr(-1), 40, 40, 40, 40, 0x0050); // on top and shown, but not activated
                Blank = form.Handle;
                Forms.Application.Run();
            }) { IsBackground = true };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
            return Wait(() => Blank != IntPtr.Zero && TopAt(new Point(60, 60)) == Blank, 5);
        }

        // Says what the next input is meant for, and waits until it can be seen there. Nothing has moved yet.
        public static void Aim(IntPtr window, int x, int y, AutomationElement? control)
        {
            (Proof.window, Proof.control, Spot, failed) = (window, control, new Point(x, y), failures);
            Need(Wait(() => Sure(() => Reaches(Spot)), 2), "what to point at is covered, disabled, replaced, gone or not where it should be");
        }

        // Is the pointer really there, and would a click reach exactly that? The quick look comes last, right before the input.
        public static bool OnAim() => Sure(() => GetCursorPos(out var at) && Near(at) && Reaches(at)
            && GetCursorPos(out at) && Near(at) && Owned(window) && HasFocus() && TopAt(at) == window);

        // Does that window really have the mouse? To lie under the pointer is not enough for that.
        public static bool Captured()
        {
            var input = new Input { Size = Marshal.SizeOf(typeof(Input)) };
            return Owned(window) && GetCursorPos(out var at) && Near(at)
                && GetGUIThreadInfo(GetWindowThreadProcessId(window, out _), ref input) && (input.Capture == window || input.Moving == window);
        }

        // Is what was pressed still there, with the mouse or at least under the pointer?
        public static bool Holds() => Sure(() => Works(control)
            && (Captured() || Owned(window) && GetCursorPos(out var at) && Near(at) && TopAt(at) == window));

        // Is the keyboard in the very box that was clicked, and its window in front? A new box of the same name is another one.
        public static bool Typing() => Sure(() => Usable() && control is not null && Works(control)
            && AutomationElement.FocusedElement.Equals(control) && Owned(window) && GetForegroundWindow() == window);

        // The text box, or else the button, of this name in this window. Text of the same name is neither.
        public static AutomationElement? Find(IntPtr window, string name, bool edit)
        {
            if (!Owned(window)) return null;
            Condition type = new PropertyCondition(AutomationElement.ControlTypeProperty, edit ? ControlType.Edit : ControlType.Text);
            return AutomationElement.FromHandle(window).FindFirst(TreeScope.Descendants,
                new AndCondition(new PropertyCondition(AutomationElement.NameProperty, name), edit ? type : new NotCondition(type)));
        }

        // What goes away while it is looked at proves nothing.
        public static bool Sure(Func<bool> look)
        {
            try { return look(); }
            catch (Exception) { return false; }
        }

        static bool Near(Point at) => Math.Abs(at.X - Spot.X) < 4 && Math.Abs(at.Y - Spot.Y) < 4;

        static IntPtr TopAt(Point at) => GetAncestor(WindowFromPoint(at), 2);

        static bool Reaches(Point at) => Usable() && (control is null || Shows(window, control, at)) && Owned(window) && HasFocus() && TopAt(at) == window;

        // The pet, the panel and the blank corner never need the focus. The picker does, up to the moment it is pressed.
        static bool HasFocus() => window == Pet || window == Panel || window == Blank || GetForegroundWindow() == window;

        static bool Works(AutomationElement? control) => control is null || control.Current.IsEnabled && !control.Current.IsOffscreen;

        // Is this very control, or something in it, what this window shows at this spot? Another one of the same name is not it,
        // whether it lies over it or has taken its place.
        public static bool Shows(IntPtr window, AutomationElement? control, Point at) => Sure(() =>
        {
            if (control is null || !Works(control) || !control.Current.BoundingRectangle.Contains(at.X, at.Y)) return false;
            var met = false;
            for (var found = AutomationElement.FromPoint(new System.Windows.Point(at.X, at.Y)); found is not null; found = TreeWalker.RawViewWalker.GetParent(found))
            {
                met |= found.Equals(control);
                if (new IntPtr(found.Current.NativeWindowHandle) == window) return met;
            }
            return false;
        });
    }

    static void Picture(string name)
    {
        var bounds = Forms.Screen.PrimaryScreen.Bounds;
        using var picture = new Bitmap(bounds.Width, bounds.Height);
        using (var canvas = Graphics.FromImage(picture)) canvas.CopyFromScreen(bounds.Location, System.Drawing.Point.Empty, bounds.Size);
        picture.Save(Path.Combine(folder, name + ".png"));
    }
}
