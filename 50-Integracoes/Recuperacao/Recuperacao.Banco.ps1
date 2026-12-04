# Somente no gravador central; Windows PowerShell 5.1 x64.
function Initialize-RecoveryDatabaseDriver {
    param([Parameter(Mandatory)][string]$DllPath)
    if ([IntPtr]::Size -ne 8 -or $PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion.Major -ne 5) {
        throw 'O gravador requer Windows PowerShell 5.1 de 64 bits.'
    }
    $dll = Get-Item -LiteralPath $DllPath -ErrorAction Stop
    if ($dll.PSIsContainer -or $dll.Name -ine 'e_sqlcipher.dll' -or $dll.FullName -notmatch '^[A-Za-z]:\\') {
        throw 'DLL SQLCipher local invalida.'
    }
    if ('ImagemTI.RecoveryDatabase' -as [type]) { throw 'Driver ja inicializado; use processo exclusivo.' }
    $source = @'
using System;
using System.IO;
using System.Text;
using System.Security;
using System.Runtime.InteropServices;
namespace ImagemTI {
 public static class RecoveryDatabase {
    const string Dll = @"__SQLCIPHER_DLL__";
    const int OK=0, ROW=100, DONE=101;
    static readonly IntPtr Transient = new IntPtr(-1);
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false,true);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] path,out IntPtr db,int flags,IntPtr vfs);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_key(IntPtr db,byte[] key,int n);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_busy_timeout(IntPtr db,int ms);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_exec(IntPtr db,byte[] sql,IntPtr cb,IntPtr arg,IntPtr error);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db,byte[] sql,int n,out IntPtr stmt,IntPtr tail);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr stmt);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr stmt,int index,byte[] value,int n,IntPtr destroy);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_blob(IntPtr stmt,int index,byte[] value,int n,IntPtr destroy);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr stmt,int col);
    [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_column_int(IntPtr stmt,int col);
    static byte[] Z(string s) { return Utf8.GetBytes(s+"\0"); }
    static void Check(int rc) { if(rc!=OK) throw new InvalidOperationException("Operacao SQLCipher nao confirmada."); }
    static void Exec(IntPtr db,string sql) { Check(sqlite3_exec(db,Z(sql),IntPtr.Zero,IntPtr.Zero,IntPtr.Zero)); }
    static IntPtr Prepare(IntPtr db,string sql) {
        IntPtr stmt=IntPtr.Zero;
        int rc=sqlite3_prepare_v2(db,Z(sql),-1,out stmt,IntPtr.Zero);
        if(rc!=OK) { if(stmt!=IntPtr.Zero) sqlite3_finalize(stmt); Check(rc); }
        return stmt;
    }
    static string Text(IntPtr db,string sql) {
        IntPtr stmt=Prepare(db,sql);
        try {
            if(sqlite3_step(stmt)!=ROW) throw new InvalidOperationException("Consulta SQLCipher invalida.");
            return Marshal.PtrToStringAnsi(sqlite3_column_text(stmt,0));
        } finally { sqlite3_finalize(stmt); }
    }
    static void ApplyKey(IntPtr db,SecureString password) {
        if(password==null || password.Length==0) throw new InvalidOperationException("Chave ausente.");
        IntPtr ptr=IntPtr.Zero; char[] chars=null; byte[] key=null;
        try {
            ptr=Marshal.SecureStringToGlobalAllocUnicode(password);
            chars=new char[password.Length];
            Marshal.Copy(ptr,chars,0,chars.Length);
            key=Utf8.GetBytes(chars);
            Check(sqlite3_key(db,key,key.Length));
        } finally {
            if(key!=null) Array.Clear(key,0,key.Length);
            if(chars!=null) Array.Clear(chars,0,chars.Length);
            if(ptr!=IntPtr.Zero) Marshal.ZeroFreeGlobalAllocUnicode(ptr);
        }
    }
    static IntPtr Open(string path,SecureString password,bool create,bool readOnly=false) {
        if(!create && (!File.Exists(path) || new FileInfo(path).Length==0)) throw new InvalidOperationException("Banco ativo ausente.");
        IntPtr db=IntPtr.Zero;
        try {
            Check(sqlite3_open_v2(Z(path),out db,create?6:(readOnly?1:2),IntPtr.Zero));
            ApplyKey(db,password);
            if(String.IsNullOrEmpty(Text(db,"PRAGMA cipher_version;"))) throw new InvalidOperationException("SQLCipher indisponivel.");
            Exec(db,"SELECT count(*) FROM sqlite_master;");
            Check(sqlite3_busy_timeout(db,5000));
            Exec(db,"PRAGMA temp_store=MEMORY;");
            if(!readOnly) {
                if(!String.Equals(Text(db,"PRAGMA journal_mode=DELETE;"),"delete",StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Modo de journal nao permitido.");
                Exec(db,"PRAGMA synchronous=FULL;");
            }
            return db;
        } catch { if(db!=IntPtr.Zero) sqlite3_close(db); throw; }
    }
    static void Bind(IntPtr stmt,string file,string utc,byte[] content) {
        byte[] a=Utf8.GetBytes(file), b=Utf8.GetBytes(utc);
        Check(sqlite3_bind_text(stmt,1,a,a.Length,Transient));
        Check(sqlite3_bind_text(stmt,2,b,b.Length,Transient));
        Check(sqlite3_bind_blob(stmt,3,content,content.Length,Transient));
    }
    public static void Validate(string path,SecureString password) {
        IntPtr db=Open(path,password,false,true);
        try { Exec(db,"SELECT arquivo,alterado_utc,conteudo FROM registros LIMIT 0;"); }
        finally { Check(sqlite3_close(db)); }
    }
    public static void Write(string path,SecureString password,string file,string utc,byte[] content) {
        IntPtr db=Open(path,password,false); bool transaction=false;
        try {
            Exec(db,"BEGIN IMMEDIATE;"); transaction=true;
            IntPtr stmt=Prepare(db,"INSERT OR IGNORE INTO registros(arquivo,alterado_utc,conteudo) VALUES(?1,?2,?3);");
            try { Bind(stmt,file,utc,content); if(sqlite3_step(stmt)!=DONE) throw new InvalidOperationException("Insercao nao confirmada."); }
            finally { sqlite3_finalize(stmt); }
            // Idempotencia: um ID existente so e aceito com data e BLOB identicos.
            stmt=Prepare(db,"SELECT count(*) FROM registros WHERE arquivo=?1 AND alterado_utc=?2 AND conteudo=?3;");
            try {
                Bind(stmt,file,utc,content);
                if(sqlite3_step(stmt)!=ROW || sqlite3_column_int(stmt,0)!=1) throw new InvalidOperationException("Conflito de identificador.");
            } finally { sqlite3_finalize(stmt); }
            Exec(db,"COMMIT;"); transaction=false;
        } finally {
            if(transaction) { try { Exec(db,"ROLLBACK;"); } catch {} }
            Check(sqlite3_close(db));
        }
    }
    // Somente autoteste local com caminho novo; jamais chamado pelo servidor.
    public static void CreateTestDatabase(string path,SecureString password) {
        if(File.Exists(path)) throw new InvalidOperationException("Fixture ja existe.");
        IntPtr db=Open(path,password,true);
        try { Exec(db,"CREATE TABLE registros(arquivo TEXT PRIMARY KEY,alterado_utc TEXT NOT NULL,conteudo BLOB NOT NULL);"); }
        finally { Check(sqlite3_close(db)); }
    }
    public static int CountTestRecords(string path,SecureString password) {
        IntPtr db=Open(path,password,false,true);
        try {
            IntPtr stmt=Prepare(db,"SELECT count(*) FROM registros;");
            try { if(sqlite3_step(stmt)!=ROW) throw new InvalidOperationException("Consulta invalida."); return sqlite3_column_int(stmt,0); }
            finally { sqlite3_finalize(stmt); }
        } finally { Check(sqlite3_close(db)); }
    }
 }
}
'@
    Add-Type -TypeDefinition ($source.Replace('__SQLCIPHER_DLL__',$dll.FullName.Replace('"','""'))) -Language CSharp -ErrorAction Stop
}

function Publish-RecoverySnapshot {
    param([string]$DatabasePath,[string]$SnapshotPath)
    # O chamador mantem lock exclusivo do gravador desde antes da transacao.
    # Todas as conexoes SQLCipher estao fechadas; journal DELETE, sem sidecars.
    foreach ($suffix in @('-journal','-wal','-shm')) {
        if ([IO.File]::Exists($DatabasePath + $suffix)) { throw 'Banco ativo com journal pendente.' }
    }
    if (-not [IO.File]::Exists($SnapshotPath)) { throw 'Copia historica de consulta ausente.' }
    $temp = Join-Path (Split-Path -Parent $SnapshotPath) ('.logsenha-' + [guid]::NewGuid().ToString('N') + '.db.tmp')
    try {
        [IO.File]::Copy($DatabasePath,$temp,$false)
        # Publicacao atomica no mesmo diretorio. Nao apagar a copia anterior se falhar.
        [IO.File]::Replace($temp,$SnapshotPath,$null)
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}
