#!/usr/bin/env python3
"""Install or update the already-built, single-user receiver. No system SSH changes."""
import os, stat, pathlib, subprocess, plistlib, shutil, sys, time, datetime, re, tempfile

os.umask(0o077)
P = pathlib.Path
project = P(__file__).resolve().parents[1]
base = P.home() / "Library/Application Support/Suihang"
label = "local.suihang.ipad"
agent = P.home() / "Library/LaunchAgents" / (label+".plist")
domain = "gui/"+str(os.getuid())
service = domain+"/"+label
exe = base/"Suihang"
source = project/".build/release/Suihang"
marker = base/".installation"
pair = base/"paired_key"
host = base/"host_ed25519"
config = base/"sshd_config"
license_file = base/"sidecarctl-MIT.txt"
managed = [exe,config,license_file,agent]
def run(*args,**kwargs):
    return subprocess.run(list(map(str,args)),check=True,**kwargs)
def loaded():
    return subprocess.run(["/bin/launchctl","print",service],capture_output=True).returncode == 0
def stop():
    if loaded():
        run("/bin/launchctl","bootout",service)
        for _ in range(100):
            if not loaded(): break
            time.sleep(.1)
        if loaded(): raise RuntimeError("现有进程仍未退出")
def put(dest,data,mode=0o600):
    with tempfile.NamedTemporaryFile(dir=dest.parent,delete=False) as f:
        f.write(data)
        os.fchmod(f.fileno(),mode)
    os.replace(f.name,dest)
def start():
    run("/bin/launchctl","bootstrap",domain,agent)
    time.sleep(1)
    status=run("/bin/launchctl","print",service,capture_output=True,text=True).stdout
    if "state = running" not in status: raise RuntimeError("接收端未运行")
    if config.exists():
        settings=run("/usr/sbin/sshd","-T","-f",config,capture_output=True,text=True).stdout
        if not all(item in settings.lower().splitlines() for item in ["port 49272","permitrootlogin no","permittty no",
            "disableforwarding yes","passwordauthentication no","authenticationmethods publickey",
            "permituserrc no","pubkeyacceptedalgorithms ssh-ed25519","kbdinteractiveauthentication no",
            f"forcecommand exec '{exe}' request".lower(),f"authorizedkeysfile {pair}".lower()]):
            raise RuntimeError("未通过 SSH 安全设置验证")
        for _ in range(25):
            result=subprocess.run(["/usr/sbin/lsof","-nP","-a","-u",str(os.getuid()),"-c","sshd","-iTCP:49272","-sTCP:LISTEN"],capture_output=True,text=True)
            if result.returncode == 0: break
            time.sleep(.2)
        if result.returncode != 0: raise RuntimeError("未检测到独立 SSH 监听")
        if "*:49272" in result.stdout: raise RuntimeError("拒绝通配地址")
def main():
    if not os.getuid() or base.is_symlink() or agent.is_symlink():
        raise SystemExit("请用本机个人账户运行，安装目录不能是符号链接。")
    if base.exists() and (not marker.is_file() or marker.read_text()!=label or base.stat().st_uid!=os.getuid() or base.stat().st_mode & 0o077):
        raise SystemExit("安装目录已有其他内容或权限异常。")
    if not base.exists() and (agent.exists() or loaded()): raise SystemExit("存在同名服务，未改动。")
    if agent.exists():
        data=plistlib.loads(agent.read_bytes())
        if data.get("ProgramArguments")!=[str(exe),"serve"]: raise SystemExit("同名服务来源不符。")
    if sys.argv[1:]==["--uninstall"]:
        if not base.exists(): return
        stop()
        dest=base.with_name("Suihang.disabled-"+str(int(time.time())))
        if agent.exists(): agent.rename(base/agent.name)
        base.rename(dest)
        print("已停用并保留可恢复副本",dest)
        return
    if len(sys.argv)!=3 or not sys.argv[1].strip(): raise SystemExit("install.py 'iPad 设备名称' 公钥文件路径")
    key=P(sys.argv[2]).read_text().strip().split()
    if len(key)<2 or key[0]!="ssh-ed25519" or not re.fullmatch(r"[A-Za-z0-9+/]{68}",key[1]):
        raise SystemExit("需要快捷指令的 Ed25519 公钥。")
    run("/usr/bin/ssh-keygen","-lf",sys.argv[2],stdout=subprocess.DEVNULL)
    paired=("restrict "+key[0]+" "+key[1]+"\n").encode()
    if pair.exists() and paired!=pair.read_bytes(): raise SystemExit("已绑定另一公钥，拒绝覆盖。")
    run("/usr/bin/codesign","--verify","--strict",source)
    if not base.exists():
        base.mkdir(mode=0o700)
        put(marker,label.encode())
    agent.parent.mkdir(exist_ok=True)
    if not pair.exists(): put(pair,paired)
    if not host.exists():
        run("/usr/bin/ssh-keygen","-q","-t","ed25519","-N","","-C",label,"-f",host)
    for f in (host,pair):
        if f.is_symlink() or f.stat().st_mode & 0o077 or f.stat().st_uid!=os.getuid(): raise RuntimeError("密钥权限异常")
    run(source,"pin",sys.argv[1])
    timestamp=datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    before=base/"recovery"/timestamp
    was_running=loaded()
    old=[path for path in managed if path.exists()]
    if old:
        before.mkdir(parents=True)
        for path in old: shutil.copy2(path,before/path.name)
    plist={"Label":label,"ProgramArguments":[str(exe),"serve"],"RunAtLoad":True,
           "KeepAlive":{"SuccessfulExit":False},"LimitLoadToSessionType":"Aqua",
           "ProcessType":"Background","ThrottleInterval":15,"Umask":0o077,
           "StandardOutPath":"/dev/null","StandardErrorPath":"/dev/null"}
    try:
        stop()
        put(exe,source.read_bytes(),0o700)
        put(license_file,(project/"Licenses/sidecarctl-MIT.txt").read_bytes())
        put(agent,plistlib.dumps(plist))
        run("/usr/bin/plutil","-lint",agent)
        run("/usr/bin/codesign","--verify","--strict",exe)
        run(exe,"preflight")
        start()
    except BaseException:
        stop()
        for path in managed:
            if path in old:
                put(path,(before/path.name).read_bytes(),stat.S_IMODE((before/path.name).stat().st_mode))
            elif path.exists():
                dest=base/"failed"/timestamp
                dest.mkdir(parents=True,exist_ok=True)
                path.rename(dest/path.name)
        if was_running: start()
        raise
    print("当前用户的随航接收端已就绪，系统远程登录不变。")
    run("/usr/bin/ssh-keygen","-lf",str(host)+".pub")
if __name__=="__main__": main()
