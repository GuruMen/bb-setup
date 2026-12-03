Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-LocalPath([string]$Path) {
    if ($Path -notmatch '^[A-Za-z]:\\') { throw "Use an absolute local Windows path." }
    $fullPath = [IO.Path]::GetFullPath($Path)
    $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($fullPath))
    if (!$drive.IsReady -or $drive.DriveType -notin @('Fixed', 'Removable')) {
        throw "The path must be on a ready local drive."
    }
    for ($parent = $fullPath; $parent; $parent = Split-Path -LiteralPath $parent) {
        if ((Test-Path -LiteralPath $parent) -and
            ((Get-Item -LiteralPath $parent -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Junctions, mounted folders, and redirected paths are unsupported: $parent"
        }
    }
    return $fullPath
}

function Test-PathInside([string]$Path, [string]$Root) {
    $parent = $Root.TrimEnd('\')
    return ($Path.TrimEnd('\').Equals($parent, [StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($parent + '\', [StringComparison]::OrdinalIgnoreCase))
}

function New-PrivateDirectory([string]$Path) {
    if (Test-Path -LiteralPath $Path) { throw "Destination already exists: $Path" }
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18')) {
        $identity = New-Object Security.Principal.SecurityIdentifier $sid
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            $identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $security.AddAccessRule($rule)
    }
    # CreateDirectory with the ACL sets permissions at creation on Windows PowerShell 5.1.
    [IO.Directory]::CreateDirectory($Path, $security) | Out-Null
}

function Test-ExcludedName([string]$Name) {
    return ($Name -match '^(?:\.env(?:\.|$)|(?:\.|\.sandbox-)?secrets$|\.git$|node_modules$|\.venv$|\.ssh$|\.gnupg$|auth(?:[._-]|$)|cookies(?:[._-]|$)|credentials?(?:[._-]|$)|id_(?:rsa|ecdsa|ed25519)(?:[._-]|$)|machine-environment-key$|desktop-profile$)' -or
        $Name -match '(?:\.(?:pem|pfx|p12|key|kdbx|lock)$|-(?:shm)$|^LOCK$|(?:^|[._-])(?:token|secret|password|credential)s?(?:[._-]|$))')
}

function Get-TreeFiles([string]$Root, [switch]$RejectExcluded) {
    $directories = New-Object 'Collections.Generic.Stack[string]'
    $directories.Push($Root)
    while ($directories.Count) {
        foreach ($item in Get-ChildItem -LiteralPath $directories.Pop() -Force -ErrorAction Stop) {
            if ((Test-ExcludedName $item.Name) -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                if ($RejectExcluded) { throw 'Extracted content contains a prohibited item.' }
                continue
            }
            if ($item.PSIsContainer) { $directories.Push($item.FullName) }
            else { $item }
        }
    }
}

function Test-Sqlite([string]$Path) {
    if (!('Recovery.Sqlite' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace Recovery {
    public static class Sqlite {
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int sqlite3_open_v2(byte[] name, out IntPtr db, int flags, IntPtr vfs);
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int length, out IntPtr statement, IntPtr tail);
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int sqlite3_step(IntPtr statement);
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int sqlite3_finalize(IntPtr statement);
        [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int sqlite3_close(IntPtr db);

        public static bool Check(string path) {
            IntPtr db = IntPtr.Zero;
            IntPtr statement = IntPtr.Zero;
            try {
                if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 1, IntPtr.Zero) != 0)
                    return false;
                // Report only success or failure. Never print database rows or diagnostic text.
                byte[] sql = Encoding.ASCII.GetBytes("PRAGMA integrity_check;\0");
                return sqlite3_prepare_v2(db, sql, -1, out statement, IntPtr.Zero) == 0
                    && sqlite3_step(statement) == 100
                    && Marshal.PtrToStringAnsi(sqlite3_column_text(statement, 0)) == "ok"
                    && sqlite3_step(statement) == 101;
            } finally {
                if (statement != IntPtr.Zero) sqlite3_finalize(statement);
                if (db != IntPtr.Zero) sqlite3_close(db);
            }
        }
    }
}
'@
    }
    if (![Recovery.Sqlite]::Check($Path)) {
        throw 'SQLite integrity_check failed on the isolated copy, or SQLite could not open the file.'
    }
}

function Get-Hash([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Assert-OfficialDuplicatiZip([string]$Path) {
    if ((Get-Hash $Path) -ne '4F0F9932BA6D2638C548B9DCB4AC7AB2FD14D244955391AEBF168F5F3F88E641') {
        throw 'Official Duplicati ZIP SHA-256 mismatch.'
    }
}
