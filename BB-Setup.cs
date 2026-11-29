using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

[assembly: AssemblyTitle("BB Setup")]
[assembly: AssemblyDescription("Independent installer for BB on Windows")]
[assembly: AssemblyProduct("BB Setup")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]
[assembly: AssemblyInformationalVersion("1.0.0")]

internal static class BbSetup
{
    private const string Title = "Установка BB";
    private const string Feed = "https://github.com/get-bb/bb/releases/download/desktop-latest/";
    private const string OfflineFile = "bb-0.50.1-x64.exe";
    private const string OfflineSha512 = "ye1GIOdP7T1ojopfGKyzMbMRN0ohXBuWtC0TUc8ja1i89cHIyN6kB+4Di7exFNpB0/tWUnvZtGyArecClVG+dw==";
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall";
    private const string UninstallerName = "Uninstall bb.exe";

    [STAThread]
    private static int Main()
    {
        Application.EnableVisualStyles();
        using (var mutex = new Mutex(false, @"Local\BbFolderSetup"))
        {
            bool acquired;
            try { acquired = mutex.WaitOne(0); }
            catch (AbandonedMutexException) { acquired = true; }
            if (!acquired)
            {
                MessageBox.Show("Мастер установки BB уже запущен.", Title);
                return 1;
            }

            try
            {
                using (var picker = new FolderBrowserDialog())
                {
                    picker.Description = "Выбери или создай папку для BB на разблокированном диске.";
                    if (picker.ShowDialog() == DialogResult.OK)
                        Install(picker.SelectedPath);
                }
                return 0;
            }
            catch (Exception error)
            {
                MessageBox.Show(error.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
            finally { mutex.ReleaseMutex(); }
        }
    }

    private static void Install(string selection)
    {
        var root = Path.GetFullPath(selection);
        var volume = Path.GetPathRoot(root);
        if (!Regex.IsMatch(volume, @"^[a-zA-Z]:\\$") || SamePath(root, volume))
            throw new InvalidOperationException(@"Выбери папку внутри разблокированного диска, например X:\BB.");
        var drive = new DriveInfo(volume);
        if (!drive.IsReady || (drive.DriveType != DriveType.Fixed && drive.DriveType != DriveType.Removable))
            throw new InvalidOperationException("Выбранная папка должна находиться на доступном локальном диске.");

        var app = Path.Combine(root, "app");
        var appExe = Path.Combine(app, "bb.exe");
        var data = Path.Combine(root, "data");
        var codex = Path.Combine(root, "codex");
        var projects = Path.Combine(root, "projects");
        var staging = Path.Combine(root, "setup-temp");
        var roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var profile = Path.Combine(root, "desktop-profile");
        var cache = Path.Combine(root, "update-cache");
        var profileLink = Path.Combine(roaming, "bb");
        var cacheLink = Path.Combine(local, "bb-updater");
        var directories = new[] { app, data, codex, projects, staging, profile, cache };

        if (RegistrationExists(null) || File.Exists(Path.Combine(local, @"Programs\bb\bb.exe")) || BbIsRunning())
            throw new InvalidOperationException("Обнаружена установленная или запущенная копия BB. Мастер предназначен для чистой установки.");

        CheckEnvironment("BB_DATA_DIR", data);
        CheckEnvironment("CODEX_HOME", codex);
        foreach (var directory in directories)
            CheckDirectory(directory);
        if (Directory.Exists(app) && Directory.EnumerateFileSystemEntries(app).Any())
            throw new InvalidOperationException("Папка приложения не пуста: " + app);
        bool hasProfile = CheckLink(profileLink, profile, root);
        bool hasCache = CheckLink(cacheLink, cache, root);

        var summary = "Установить официальный BB в " + app + "?\n\n" +
            "Данные BB, Codex, профиль окна и кэш обновлений будут в " + root + ".\n\n" +
            "BB_DATA_DIR и CODEX_HOME будут заданы для текущей учётной записи Windows. " +
            "Мастер создаст новую установку без переноса прежних данных.";
        if (MessageBox.Show(summary, Title, MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2) != DialogResult.Yes)
            return;

        Directory.CreateDirectory(staging);
        var installer = Path.Combine(staging, "bb-" + Guid.NewGuid().ToString("N") + ".exe");
        try
        {
            if (!PrepareInstaller(installer))
                return;
            foreach (var directory in directories)
                Directory.CreateDirectory(directory);
            if (!hasProfile)
                CreateJunction(profileLink, profile);
            if (!hasCache)
                CreateJunction(cacheLink, cache);

            WriteEnvironment("BB_DATA_DIR", data);
            WriteEnvironment("CODEX_HOME", codex);

            Console.WriteLine("Запускаю официальный установщик BB...");
            // NSIS takes the entire raw command line after /D=, including spaces.
            var start = new ProcessStartInfo(installer, "/S /D=" + app);
            start.UseShellExecute = false;
            start.WorkingDirectory = staging;
            start.EnvironmentVariables["TEMP"] = staging;
            start.EnvironmentVariables["TMP"] = staging;
            using (var setup = Process.Start(start))
            {
                setup.WaitForExit();
                if (setup.ExitCode != 0 || !File.Exists(appExe) ||
                    !File.Exists(Path.Combine(app, @"resources\app-update.yml")) ||
                    !RegistrationExists(Path.Combine(app, UninstallerName)))
                    throw new InvalidOperationException("Не удалось подтвердить установку в " + app +
                        ". Код установщика BB: " + setup.ExitCode + ".");
            }

            if (MessageBox.Show("BB установлен в " + app + ".\n\nЗапустить его сейчас?",
                    Title, MessageBoxButtons.YesNo, MessageBoxIcon.Information) == DialogResult.Yes)
            {
                using (Process.Start(new ProcessStartInfo(appExe) {
                    UseShellExecute = false, WorkingDirectory = projects
                })) { }
            }
        }
        finally
        {
            try { File.Delete(installer); }
            catch (IOException) { Console.WriteLine("Установщик сохранён в " + installer); }
            catch (UnauthorizedAccessException) { Console.WriteLine("Установщик сохранён в " + installer); }
        }
    }

    private static bool PrepareInstaller(string destination)
    {
        try
        {
            DownloadInstaller(destination);
            return true;
        }
        catch (WebException error)
        {
            var message = "Не удалось скачать BB. Выбрать уже скачанный официальный " + OfflineFile + "?\n\n" +
                error.Message;
            if (MessageBox.Show(message, Title, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
                return false;
            using (var picker = new OpenFileDialog())
            {
                picker.Title = "Выбери официальный " + OfflineFile;
                picker.Filter = "Установщик BB|" + OfflineFile;
                if (picker.ShowDialog() != DialogResult.OK)
                    return false;
                File.Copy(picker.FileName, destination, true);
                VerifyInstaller(destination, OfflineSha512);
                return true;
            }
        }
    }

    private static void DownloadInstaller(string destination)
    {
        Console.WriteLine("Проверяю официальный канал обновлений BB...");
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        using (var client = new WebClient())
        {
            string manifest = client.DownloadString(Feed + "latest.yml");
            var release = ReadRelease(manifest);
            Console.WriteLine("Скачиваю " + release.Item1 + "...");
            client.DownloadFile(Feed + release.Item1, destination);
            VerifyInstaller(destination, release.Item2);
        }
    }

    private static void VerifyInstaller(string path, string expectedHash)
    {
        if (!String.Equals(InstallerHash(path), expectedHash, StringComparison.Ordinal))
            throw new InvalidDataException("SHA-512 файла отличается от манифеста BB. Запуск отменён.");
    }

    private static Tuple<string, string> ReadRelease(string manifest)
    {
        var file = Regex.Match(manifest, @"^path: (bb-[0-9]+\.[0-9]+\.[0-9]+-x64\.exe)\r?$", RegexOptions.Multiline);
        var hash = Regex.Match(manifest, @"^sha512: ([A-Za-z0-9+/]{86}==)\r?$", RegexOptions.Multiline);
        if (!file.Success || !hash.Success)
            throw new InvalidDataException("В манифесте BB нет ожидаемого Windows-установщика или его SHA-512.");
        return Tuple.Create(file.Groups[1].Value, hash.Groups[1].Value);
    }

    private static string InstallerHash(string path)
    {
        using (var stream = File.OpenRead(path))
        using (var sha512 = SHA512.Create())
            return Convert.ToBase64String(sha512.ComputeHash(stream));
    }

    private static bool BbIsRunning()
    {
        var processes = Process.GetProcessesByName("bb");
        foreach (var process in processes)
            process.Dispose();
        return processes.Length != 0;
    }

    private static bool RegistrationExists(string expectedUninstaller)
    {
        foreach (var hive in new[] { RegistryHive.CurrentUser, RegistryHive.LocalMachine })
        foreach (var view in new[] { RegistryView.Registry64, RegistryView.Registry32 })
        using (var key = RegistryKey.OpenBaseKey(hive, view))
        using (var apps = key.OpenSubKey(UninstallKey))
        {
            if (apps == null)
                continue;
            foreach (var name in apps.GetSubKeyNames())
            using (var app = apps.OpenSubKey(name))
            {
                var uninstall = app == null ? null : app.GetValue("UninstallString") as string;
                if (uninstall == null)
                    continue;
                var exe = Regex.Match(uninstall, "^\\\"([^\\\"]+\\\\Uninstall bb\\.exe)\\\"", RegexOptions.IgnoreCase);
                if (exe.Success && (expectedUninstaller == null || SamePath(exe.Groups[1].Value, expectedUninstaller)))
                    return true;
            }
        }
        return false;
    }

    private static void CheckEnvironment(string name, string expected)
    {
        foreach (var scope in new[] { EnvironmentVariableTarget.User, EnvironmentVariableTarget.Machine })
        {
            var value = Environment.GetEnvironmentVariable(name, scope);
            if (!String.IsNullOrEmpty(value) && !SamePath(value, expected))
                throw new InvalidOperationException(name + " уже указывает на другую папку.");
        }
    }

    private static void WriteEnvironment(string name, string value)
    {
        Environment.SetEnvironmentVariable(name, value, EnvironmentVariableTarget.User);
        Environment.SetEnvironmentVariable(name, value, EnvironmentVariableTarget.Process);
    }

    private static bool SamePath(string first, string second)
    {
        return String.Equals(first.TrimEnd('\\'), second.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
    }

    private static FileAttributes? Attributes(string path)
    {
        try { return File.GetAttributes(path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private static void CheckDirectory(string path)
    {
        var attributes = Attributes(path);
        if (attributes.HasValue &&
            (!attributes.Value.HasFlag(FileAttributes.Directory) ||
                attributes.Value.HasFlag(FileAttributes.ReparsePoint)))
            throw new InvalidOperationException("Нужна обычная папка: " + path);
    }

    private static bool CheckLink(string link, string target, string root)
    {
        if (SamePath(link, root) || root.StartsWith(link + "\\", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Выбери папку вне каталога профиля и кэша BB.");

        var attributes = Attributes(link);
        if (!attributes.HasValue)
            return false;
        if (attributes.Value.HasFlag(FileAttributes.ReparsePoint) &&
            Directory.Exists(target) && Directory.Exists(link) &&
            SamePath(FinalPath(link), FinalPath(target)))
            return true;

        throw new InvalidOperationException("Профиль или кэш уже существует: " + link +
            ". Мастер не меняет существующий каталог.");
    }

    private static void CreateJunction(string link, string target)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"),
            "/d /v:off /c mklink /J \"%BB_SETUP_LINK%\" \"%BB_SETUP_TARGET%\"");
        start.UseShellExecute = false;
        start.EnvironmentVariables["BB_SETUP_LINK"] = link;
        start.EnvironmentVariables["BB_SETUP_TARGET"] = target;
        using (var command = Process.Start(start))
        {
            command.WaitForExit();
            if (command.ExitCode != 0 || !SamePath(FinalPath(link), FinalPath(target)))
                throw new IOException("Не удалось перенаправить каталог Windows: " + link);
        }
    }

    private static string FinalPath(string path)
    {
        const uint BackupSemantics = 0x02000000;
        using (var handle = CreateFile(path, 0, FileShare.ReadWrite | FileShare.Delete,
                IntPtr.Zero, FileMode.Open, BackupSemantics, IntPtr.Zero))
        {
            if (handle.IsInvalid)
                throw new Win32Exception(Marshal.GetLastWin32Error());
            var result = new StringBuilder(32768);
            var length = GetFinalPathNameByHandle(handle, result, (uint)result.Capacity, 0);
            if (length == 0 || length >= result.Capacity)
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return result.ToString();
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access, FileShare share,
        IntPtr security, FileMode mode, uint flags, IntPtr template);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetFinalPathNameByHandle(SafeFileHandle handle, StringBuilder path,
        uint size, uint flags);
}
