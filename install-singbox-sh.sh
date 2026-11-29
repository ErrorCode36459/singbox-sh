#!/usr/bin/env bash
# singbox-sh V2.0 review candidate — ErrorCode36459
# Single-file Bash entry point; Python 3 standard library handles JSON and transactions.
set -euo pipefail
umask 077
if [[ ${1:-} != --self-test && ${1:-} != --help && ${EUID} -ne 0 ]]; then
    echo '请以 root 运行。' >&2; exit 1
fi
if [[ ${1:-} == --help ]]; then
    printf '%s\n' 'bash install-singbox-sh-v2.0.sh         新部署 / 旧版迁移' 'sb                                    管理面板' 'bash install-singbox-sh-v2.0.sh --self-test  离线自测（不修改系统）'; exit 0
fi
if [[ ${1:-} != --self-test ]]; then
    . /etc/os-release
    case " ${ID:-} ${ID_LIKE:-} " in
        *alpine*) FAMILY=alpine;;
        *debian*|*ubuntu*) FAMILY=debian;;
        *rhel*|*fedora*|*centos*|*rocky*|*almalinux*) FAMILY=redhat;;
        *) echo '不支持的发行版' >&2; exit 1;;
    esac
    export SB_FAMILY=$FAMILY
    if ! command -v python3 >/dev/null || ! command -v curl >/dev/null || ! command -v openssl >/dev/null || ! command -v ss >/dev/null; then
        case "$FAMILY" in
            alpine) apk add --no-cache python3 curl openssl ca-certificates iproute2;;
            debian) apt-get update; DEBIAN_FRONTEND=noninteractive apt-get install -y python3 curl openssl ca-certificates iproute2;;
            redhat) if command -v dnf >/dev/null; then dnf install -y python3 curl openssl ca-certificates iproute; else yum install -y python3 curl openssl ca-certificates iproute; fi;;
        esac
    fi
fi
# A named temporary file keeps stdin available for interactive prompts.
engine=$(mktemp)
trap 'rm -f "$engine"' EXIT
cat > "$engine" <<'PY_ENGINE'
import base64
import copy
import fcntl
import hashlib
import ipaddress
import json
import os
import pathlib
import platform
import re
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from unittest import mock
import urllib.parse as url
import uuid

ROOT = pathlib.Path('/etc/sing-box')
CONFIG = ROOT / 'config.json'
META = ROOT / '.singbox-sh-v2.json'
BIN = pathlib.Path('/usr/local/lib/singbox-sh/sing-box')
PANEL = pathlib.Path('/usr/local/bin/sb')
BACKUPS = ROOT / 'backups-v2'
FAMILY = os.environ.get('SB_FAMILY', '')
UNIT = pathlib.Path('/etc/init.d/sing-box' if FAMILY == 'alpine' else '/etc/systemd/system/sing-box.service')
SOURCE = pathlib.Path(sys.argv[1]).resolve()
ARGS = sys.argv[2:]
LAUNCHER = '#!/usr/bin/env bash\n# singbox-sh V2.0 review candidate — ErrorCode36459\n# Single-file Bash entry point; Python 3 standard library handles JSON and transactions.\nset -euo pipefail\numask 077\nif [[ ${1:-} != --self-test && ${1:-} != --help && ${EUID} -ne 0 ]]; then\n    echo \'请以 root 运行。\' >&2; exit 1\nfi\nif [[ ${1:-} == --help ]]; then\n    printf \'%s\\n\' \'bash install-singbox-sh-v2.0.sh         新部署 / 旧版迁移\' \'sb                                    管理面板\' \'bash install-singbox-sh-v2.0.sh --self-test  离线自测（不修改系统）\'; exit 0\nfi\nif [[ ${1:-} != --self-test ]]; then\n    . /etc/os-release\n    case " ${ID:-} ${ID_LIKE:-} " in\n        *alpine*) FAMILY=alpine;;\n        *debian*|*ubuntu*) FAMILY=debian;;\n        *rhel*|*fedora*|*centos*|*rocky*|*almalinux*) FAMILY=redhat;;\n        *) echo \'不支持的发行版\' >&2; exit 1;;\n    esac\n    export SB_FAMILY=$FAMILY\n    if ! command -v python3 >/dev/null || ! command -v curl >/dev/null || ! command -v openssl >/dev/null || ! command -v ss >/dev/null; then\n        case "$FAMILY" in\n            alpine) apk add --no-cache python3 curl openssl ca-certificates iproute2;;\n            debian) apt-get update; DEBIAN_FRONTEND=noninteractive apt-get install -y python3 curl openssl ca-certificates iproute2;;\n            redhat) if command -v dnf >/dev/null; then dnf install -y python3 curl openssl ca-certificates iproute; else yum install -y python3 curl openssl ca-certificates iproute; fi;;\n        esac\n    fi\nfi\n# A named temporary file keeps stdin available for interactive prompts.\nengine=$(mktemp)\ntrap \'rm -f "$engine"\' EXIT\ncat > "$engine" <<\'PY_ENGINE\'\n'
RELEASE_API = 'https://api.github.com/repos/SagerNet/sing-box/releases/latest'
PROTOCOLS = [('shadowsocks','SS','ss-in'), ('hysteria2','HY2','hy2-in'), ('tuic','TUIC','tuic-in'), ('vless','VLESS Reality','vless-in'), ('anytls','AnyTLS','anytls-in'), ('snell','Snell','snell-in'), ('naive','NaiveProxy','naive-in'), ('trojan','Trojan','trojan-in')]
NAMES = {k:n for k,n,_ in PROTOCOLS}
TLS_TYPES = {'hysteria2','tuic','anytls','naive','trojan'}
MIN_VERSION = (1,14,0)
# Network access and system mutation are performed only in main(), never on import.
class Abort(Exception): pass

def log(message): print('[INFO] ' + str(message), flush=True)
def warn(message): print('[WARN] ' + str(message), file=sys.stderr, flush=True)
def ask(prompt, default=None):
    v = input(prompt).strip()
    return default if not v and default is not None else v

def yes(prompt): return ask(prompt + ' (y/N): ').lower() == 'y'

def run(args, capture=False, check=True, data=None, quiet=False):
    kwargs = {'check':check}
    if data is not None: kwargs['input'] = data
    if capture: kwargs.update(stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    elif quiet: kwargs.update(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        return subprocess.run([str(x) for x in args], **kwargs)
    except subprocess.CalledProcessError as exc:
        detail = (exc.stderr or b'').decode(errors='replace').strip()
        raise Abort('命令失败: ' + str(args[0]) + ('：' + detail if detail else '')) from exc
    except OSError as exc: raise Abort(str(exc)) from exc

def output(args, data=None): return run(args, capture=True, data=data).stdout.decode().strip()

def read_json(path):
    try: return json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError) as e: raise Abort('无法读取 JSON: %s: %s' % (path,e)) from e

def temp_file(directory, prefix='.candidate-'):
    fd, path = tempfile.mkstemp(prefix=prefix, dir=str(directory)); os.close(fd)
    return pathlib.Path(path)

def atomic_bytes(path, data, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = temp_file(path.parent)
    try:
        with tmp.open('wb') as f:
            f.write(data); f.flush(); os.fsync(f.fileno())
        tmp.chmod(mode); os.replace(str(tmp), str(path))
    finally:
        if tmp.exists(): tmp.unlink()

def atomic_json(path, data): atomic_bytes(path, (json.dumps(data, ensure_ascii=False, indent=2)+'\n').encode())

def atomic_copy(src, dst, mode=0o600):
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = temp_file(dst.parent)
    try:
        shutil.copyfile(str(src), str(tmp)); tmp.chmod(mode); os.replace(str(tmp),str(dst))
    finally:
        if tmp.exists(): tmp.unlink()

def valid_tag(tag): return isinstance(tag,str) and bool(re.fullmatch(r'[A-Za-z0-9_.-]{1,80}', tag))
def new_tag(cfg, stem):
    used = {x.get('tag') for x in cfg.get('inbounds',[])+cfg.get('outbounds',[])}
    if stem not in used: return stem
    for i in range(1,100000):
        if '%s-%d'%(stem,i) not in used: return '%s-%d'%(stem,i)
    raise Abort('标签已耗尽')

def base_config():
    return {'log':{'level':'info','timestamp':True},'dns':{'servers':[{'type':'local','tag':'local-dns'}],'final':'local-dns'},'inbounds':[], 'outbounds':[{'type':'direct','tag':'direct-out'}], 'route':{'default_domain_resolver':'local-dns','final':'direct-out','rules':[]}}

def direct_tag(cfg):
    for item in cfg.get('outbounds',[]):
        if item.get('type') == 'direct' and item.get('tag'): return item['tag']
    raise Abort('配置不存在直连出站')

def route_final(cfg):
    return cfg.get('route',{}).get('final') or cfg['outbounds'][0].get('tag')

def tags_of(rule):
    val = rule.get('inbound',[])
    if isinstance(val,str): return [val]
    return val if isinstance(val,list) else []

def plain_binding(rule):
    return isinstance(rule,dict) and set(rule).issubset({'inbound','action','outbound'}) and rule.get('action','route')=='route' and bool(tags_of(rule)) and isinstance(rule.get('outbound'),str)

def migrate_config(old):
    # Preserve every inbound, outbound, credential, certificate path and routing target.
    cfg = copy.deepcopy(old)
    if not isinstance(cfg.get('inbounds'),list) or not cfg.get('outbounds'): raise Abort('非预期的旧配置结构')
    if any(not isinstance(x,dict) or not x.get('tag') for x in cfg['inbounds']+cfg['outbounds']): raise Abort('存在未命名入站/出站，请先人工迁移')
    for group in ('inbounds','outbounds'):
        all_tags=[i['tag'] for i in cfg[group]]
        if len(all_tags)!=len(set(all_tags)): raise Abort('重复标签，请先人工修复')
    route=cfg.setdefault('route',{}); rules=route.setdefault('rules',[])
    if not isinstance(rules,list): raise Abort('无法迁移自定义 route.rules')
    if 'dns' not in cfg:
        cfg['dns']={'servers':[{'type':'local','tag':'local-dns'}],'final':'local-dns'}
    dns=cfg['dns']; servers=dns.get('servers',[])
    if not servers or any(not x.get('type') or 'address' in x for x in servers):
        raise Abort('存在旧版或自定义 DNS 格式；请先按官方迁移文档处理，原配置未改动')
    resolver=dns.get('final') or servers[0].get('tag')
    if not route.get('default_domain_resolver'):
        if not resolver: raise Abort('DNS 缺少可用的 resolver 标签')
        route['default_domain_resolver']=resolver
    final=route_final(cfg)
    if not any(x.get('type')=='direct' for x in cfg['outbounds']):
        cfg['outbounds'].append({'type':'direct','tag':new_tag(cfg,'direct-out')})
    route.setdefault('final',final or direct_tag(cfg))
    sniff=[]
    for i in cfg['inbounds']:
        if any(k in i for k in ('sniff_override_destination','domain_strategy','sniff_timeout')):
            raise Abort('发现脚本之外的旧版入站字段，请人工迁移: '+i['tag'])
        if i.pop('sniff',False): sniff.append({'inbound':[i['tag']],'action':'sniff'})
    route['rules']=sniff+[{**r,'action':'route'} if plain_binding(r) else r for r in rules]
    return cfg

def bind_config(cfg, inbound_tags, target):
    c=copy.deepcopy(cfg); selected=set(inbound_tags)
    if not selected or not selected.issubset({i['tag'] for i in c['inbounds']}): raise Abort('无效入站选择')
    if target not in {i['tag'] for i in c['outbounds']}: raise Abort('无效出站选择')
    rules=[]
    for rule in c.setdefault('route',{}).get('rules',[]):
        if plain_binding(rule):
            remaining=[x for x in tags_of(rule) if x not in selected]
            if remaining: rules.append({**rule,'inbound':remaining,'action':'route'})
        else: rules.append(rule)
    # Preserve custom route order and specificity. Earlier custom rules can override the simple binding.
    rules.append({'inbound':list(dict.fromkeys(inbound_tags)),'action':'route','outbound':target})
    c['route']['rules']=rules
    return c

def bound_target(cfg, tag):
    for rule in cfg.get('route',{}).get('rules',[]):
        if plain_binding(rule) and tag in tags_of(rule): return rule['outbound']
    return route_final(cfg)

def nonplain_route_warning(cfg):
    return any(not plain_binding(r) and r.get('action')!='sniff' for r in cfg.get('route',{}).get('rules',[]))

def references(obj, tag):
    # Conservative: reject deletion if any remaining configuration value equals the tag.
    if isinstance(obj,dict): return any(references(v,tag) for v in obj.values())
    if isinstance(obj,list): return any(references(v,tag) for v in obj)
    return obj==tag

def delete_outbound_config(cfg, tag, replacement):
    if tag==replacement or tag==direct_tag(cfg): raise Abort('不能删除直连或将出站迁移到自身')
    if tag not in {o['tag'] for o in cfg['outbounds']} or replacement not in {o['tag'] for o in cfg['outbounds']}: raise Abort('未知出站')
    c=copy.deepcopy(cfg)
    for r in c.get('route',{}).get('rules',[]):
        if plain_binding(r) and r.get('outbound')==tag: r['outbound']=replacement
    if route_final(c)==tag: c['route']['final']=replacement
    c['outbounds']=[o for o in c['outbounds'] if o['tag']!=tag]
    if references(c,tag): raise Abort('其他自定义规则/DNS/出站仍引用此标签，请先解除引用')
    return c

def b64(data): return base64.urlsafe_b64encode(data).decode().rstrip('=')
def unb64(v):
    try: return base64.b64decode(v+'='*((-len(v))%4),altchars=b'-_',validate=True)
    except (ValueError, TypeError) as e: raise Abort('Base64 格式无效') from e

def decode_pct(s):
    if re.search(r'%(?![0-9a-fA-F]{2})',s): raise Abort('URL 百分号编码无效')
    try: return url.unquote(s,errors='strict')
    except UnicodeError as e: raise Abort('URL 编码无效') from e

def valid_host(host):
    host=host.strip().strip('[]')
    try: return str(ipaddress.ip_address(host))
    except ValueError: pass
    try: host=host.encode('idna').decode('ascii').lower()
    except UnicodeError: raise Abort('域名无效')
    if len(host)>253 or not all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?',x) for x in host.rstrip('.').split('.')): raise Abort('IP 或域名无效')
    return host.rstrip('.')

def port_number(s):
    if not re.fullmatch(r'[0-9]{1,5}',str(s)) or not 1<=int(s)<=65535: raise Abort('端口必须为 1-65535 的整数')
    return int(s)

def host_uri(host): return '['+host+']' if ':' in host and not host.startswith('[') else host

def parse_ss_link(link, tag):
    if not link.startswith('ss://'): raise Abort('目前落地机出站只支持 SS 链接')
    raw=link[5:].split('#',1)[0]; base,sep,query=raw.partition('?')
    if sep and query and url.parse_qs(query).get('plugin'): raise Abort('暂不支持 SS 插件参数，未修改配置')
    if '@' not in base:
        try: base=unb64(decode_pct(base)).decode('utf-8')
        except UnicodeError as e: raise Abort('SS 链接编码错误') from e
    if '@' not in base: raise Abort('SS 链接缺少地址')
    u,hostport=base.rsplit('@',1); u=decode_pct(u)
    if ':' not in u:
        try: u=unb64(u).decode('utf-8')
        except UnicodeError as e: raise Abort('SS 凭据编码错误') from e
    if ':' not in u: raise Abort('缺少 SS 加密方式或密码')
    method,password=u.split(':',1)
    try: p=url.urlsplit('ss://'+hostport); host=valid_host(p.hostname or ''); port=port_number(p.port)
    except ValueError as e: raise Abort('SS 地址无效，IPv6 请使用方括号') from e
    if p.path not in ('','/') or p.username or not method or not password: raise Abort('SS 链接格式无效')
    if method.startswith('2022-blake3-aes-'):
        keylen=16 if method=='2022-blake3-aes-128-gcm' else 32
        for key in password.split(':'):
            if len(unb64(key))!=keylen: raise Abort('SS 2022 PSK 长度错误')
    return {'type':'shadowsocks','tag':tag,'server':host,'server_port':port,'method':method,'password':password}

def networks(inbound):
    t=inbound.get('type'); n=inbound.get('network')
    if n in ('tcp','udp') and t in ('shadowsocks','naive'): return {n}
    if t in ('hysteria2','tuic'): return {'udp'}
    if t in ('vless','anytls','trojan','vmess'): return {'tcp'}
    return {'tcp','udp'} # SS, Naive both, Snell (conservative), unknown types

def listener_ports(net):
    # ss output without process/extended columns: local endpoint precedes peer.
    text=output(['ss','-H','-l','-n','-t' if net=='tcp' else '-u'])
    found=set()
    for line in text.splitlines():
        fields=line.split()
        if len(fields)>=4:
            part=fields[-2].rsplit(':',1)[-1]
            if part.isdigit(): found.add(int(part))
    return found

def port_available(cfg, port, nets, current=None, occupied=None):
    port=port_number(port)
    for i in cfg.get('inbounds',[]):
        if i.get('tag')!=current and i.get('listen_port')==port and nets & networks(i): return False
    same=next((i for i in cfg.get('inbounds',[]) if i.get('tag')==current),None)
    for net in nets:
        if same and same.get('listen_port')==port and net in networks(same): continue
        if port in (occupied[net] if occupied is not None else listener_ports(net)): return False
    return True

def choose_port(cfg,nets,current=None):
    old=next((i.get('listen_port') for i in cfg['inbounds'] if i.get('tag')==current),None)
    while True:
        s=ask('监听端口（回车%s）: ' % ('保持 %d'%old if old else '随机可用端口'))
        try:
            if not s and old: return old
            occupied={n:listener_ports(n) for n in nets}
            if not s:
                for _ in range(500):
                    p=10000+secrets.randbelow(50001)
                    if port_available(cfg,p,nets,current,occupied): return p
                raise Abort('没有找到可用随机端口')
            p=port_number(s)
            if port_available(cfg,p,nets,current,occupied): return p
            raise Abort('该端口已被同类传输协议占用')
        except Abort as e: warn(e)

def fetch_json():
    body=output(['curl','-fsSL','--retry','3','--connect-timeout','10','--max-time','40',RELEASE_API])
    try: return json.loads(body)
    except ValueError as e: raise Abort('GitHub API 返回非 JSON') from e

def release_version(release):
    tag=release.get('tag_name','')
    if release.get('draft') is not False or release.get('prerelease') is not False or not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+',tag): raise Abort('拒绝非正式稳定版')
    version=tuple(map(int,tag[1:].split('.')))
    if version<MIN_VERSION: raise Abort('需要 sing-box 1.14.0 或更新稳定版')
    return version

def installed_version(binary):
    if not binary.exists(): return None
    s=output([binary,'version']); m=re.search(r'^sing-box version ([0-9]+)\.([0-9]+)\.([0-9]+)(?:\s|$)',s,re.M)
    return tuple(map(int,m.groups())) if m else None

def release_asset(release, family, machine):
    arch={'x86_64':'amd64','amd64':'amd64','aarch64':'arm64','arm64':'arm64'}.get(machine)
    if not arch: raise Abort('当前审核版仅支持 amd64 / arm64')
    v='.'.join(map(str,release_version(release)))
    # Official musl build is static; also avoids glibc version constraints on old RPM systems.
    suffix='-musl'
    if family!='alpine':
        libc,ver=platform.libc_ver()
        try: glibc_ok=libc=='glibc' and tuple(map(int,ver.split('.')[:2])) >= (2,31)
        except ValueError: glibc_ok=False
        if glibc_ok: suffix='-glibc'
    name='sing-box-%s-linux-%s%s.tar.gz'%(v,arch,suffix)
    asset=next((a for a in release.get('assets',[]) if a.get('name')==name),None)
    if not asset or not re.fullmatch(r'sha256:[a-fA-F0-9]{64}',asset.get('digest') or ''): raise Abort('未找到带 SHA256 的官方兼容发行文件: '+name)
    expected='https://github.com/SagerNet/sing-box/releases/download/v%s/%s'%(v,name)
    if asset.get('browser_download_url')!=expected: raise Abort('发行文件 URL 异常')
    return asset

def download_core(directory):
    release=fetch_json(); ver=release_version(release)
    if ver[:2]!=(1,14) and not yes('发现尚未验证的版本 %s，仍要尝试配置校验？'%('.'.join(map(str,ver)))): raise Abort('已取消跨版本升级')
    oldbin=BIN if BIN.exists() else pathlib.Path('/usr/bin/sing-box')
    oldver=installed_version(oldbin)
    if oldver and ver<oldver: raise Abort('最新稳定版低于当前内核，拒绝自动降级')
    asset=release_asset(release,FAMILY,platform.machine()); archive=directory/asset['name']; candidate=directory/'sing-box'
    log('下载稳定版 v%s (%s)'%('.'.join(map(str,ver)),asset['name']))
    run(['curl','-fL','--retry','3','--connect-timeout','10','--max-time','240','-o',archive,asset['browser_download_url']])
    h=hashlib.sha256()
    with archive.open('rb') as f:
        for block in iter(lambda:f.read(1024*1024),b''): h.update(block)
    if h.hexdigest()!=asset['digest'].split(':',1)[1].lower(): raise Abort('SHA256 校验失败')
    # Never extract paths or symlinks from the archive.
    with tarfile.open(str(archive),'r:gz') as tf:
        matches=[m for m in tf.getmembers() if pathlib.PurePosixPath(m.name).name=='sing-box' and m.isfile()]
        if len(matches)!=1 or not 0<matches[0].size<200*1024*1024: raise Abort('发行压缩包结构异常')
        with tf.extractfile(matches[0]) as src, candidate.open('wb') as dst: shutil.copyfileobj(src,dst)
    candidate.chmod(0o700)
    if installed_version(candidate)!=ver: raise Abort('下载内核版本不一致')
    return candidate

def svc(*args, check=True, quiet=False):
    if FAMILY=='alpine': return run(['rc-service','sing-box',*args],check=check,quiet=quiet)
    return run(['systemctl',*args,'sing-box'],check=check,quiet=quiet)

def active():
    return svc('status' if FAMILY=='alpine' else 'is-active',check=False,quiet=True).returncode==0

def enabled():
    if FAMILY=='alpine': return run(['rc-update','show','default'],capture=True,check=False).stdout.decode().split().count('sing-box')>0
    return svc('is-enabled',check=False,quiet=True).returncode==0

def enable(flag):
    if FAMILY=='alpine': run(['rc-update','add' if flag else 'del','sing-box','default'])
    else: svc('enable' if flag else 'disable')

def reload_units():
    if FAMILY!='alpine': run(['systemctl','daemon-reload'])

def health():
    for _ in range(3):
        time.sleep(1)
        if not active(): raise Abort('服务未持续运行，请检查日志')

def check_config(binary, candidate):
    run([binary,'check','-c',candidate])

def make_backup(label, full=True):
    BACKUPS.mkdir(parents=True,exist_ok=True); BACKUPS.chmod(0o700)
    folder=pathlib.Path(tempfile.mkdtemp(prefix=label+'-',dir=str(BACKUPS)))
    items=[(CONFIG,'config.json'),(META,'metadata.json')]
    if full: items.extend([(BIN,'sing-box'),(UNIT,'service'),(PANEL,'sb')])
    for p,n in items:
        if p.exists(): shutil.copy2(str(p),str(folder/n)); (folder/n).chmod(0o700 if n in ('sing-box','sb') else 0o600)
    log('备份位置: '+str(folder))
    return folder

def restore_file(folder,name,dest,mode):
    src=folder/name
    if src.exists(): atomic_copy(src,dest,mode)
    elif dest.exists(): dest.unlink()

def service_definition():
    if FAMILY=='alpine':
        return ('#!/sbin/openrc-run\nname="sing-box"\ncommand="%s"\ncommand_args="run -c %s"\nsupervisor=supervise-daemon\npidfile="/run/${RC_SVCNAME}.pid"\noutput_log="/var/log/sing-box.log"\nerror_log="/var/log/sing-box.err"\ndepend() { need net; after firewall; }\n'% (BIN,CONFIG)).encode()
    return ('[Unit]\nDescription=Sing-box Proxy Server (singbox-sh)\nAfter=network-online.target nss-lookup.target\nWants=network-online.target\n[Service]\nType=simple\nUser=root\nWorkingDirectory=%s\nExecStart=%s run -c %s\nRestart=on-failure\nRestartSec=5s\nLimitNOFILE=1048576\n[Install]\nWantedBy=multi-user.target\n'%(ROOT,BIN,CONFIG)).encode()

def panel_bytes():
    # A generated relay installer may contain the SS payload; strip it before installing sb.
    if SOURCE.is_file():
        src=SOURCE.read_bytes()
    else:
        # Process substitution supplies a non-seekable script. Rebuild the same launcher.
        src=LAUNCHER.encode()+pathlib.Path(sys.argv[0]).read_bytes()+b'PY_ENGINE\npython3 "$engine" "$0" "$@"\n'
    src=re.sub(br'^export SB_RELAY_PAYLOAD=.*\n',b'',src,flags=re.M)
    if not src.startswith(b'#!/usr/bin/env bash') or b'PY_ENGINE' not in src: raise Abort('请先保存脚本文件，再运行 bash 文件名，不支持直接管道安装')
    return src

def install_transaction(cfg, meta, binary, fresh=False):
    ROOT.mkdir(parents=True,exist_ok=True); candidate=temp_file(ROOT)
    try:
        atomic_json(candidate,cfg); check_config(binary,candidate)
        panel=panel_bytes(); folder=make_backup('deploy')
        was_active,was_enabled=active(),enabled()
        # Existing user-supplied service definitions outside the original project's shape are not silently replaced.
        if UNIT.is_symlink(): raise Abort('服务文件为符号链接，请先人工确认迁移')
        if UNIT.exists() and not BIN.exists():
            service=UNIT.read_bytes()
            original_service=('/usr/bin/sing-box' in service.decode(errors='replace') and str(CONFIG) in service.decode(errors='replace'))
            if service!=service_definition() and not original_service: raise Abort('检测到非原项目服务文件，拒绝自动覆盖')
        if FAMILY!='alpine' and pathlib.Path('/etc/systemd/system/sing-box.service.d').exists():
            raise Abort('发现 systemd 自定义 drop-in，请先人工确认迁移')
        try:
            if was_active: svc('stop')
            atomic_copy(binary,BIN,0o700)
            os.replace(str(candidate),str(CONFIG)); atomic_json(META,meta)
            atomic_bytes(UNIT,service_definition(),0o755 if FAMILY=='alpine' else 0o644)
            reload_units(); svc('start'); health()
            atomic_bytes(PANEL,panel,0o700)
            if fresh or was_enabled: enable(True)
            if not fresh and not was_active: svc('stop')
        except (Exception,KeyboardInterrupt):
            warn('部署失败，尝试恢复旧内核、配置、面板及服务')
            svc('stop',check=False,quiet=True)
            try:
                if fresh and not was_enabled: enable(False)
            except Abort: warn('取消开机自启失败，请人工检查')
            for n,p,m in [('sing-box',BIN,0o700),('config.json',CONFIG,0o600),('metadata.json',META,0o600),('service',UNIT,0o755 if FAMILY=='alpine' else 0o644),('sb',PANEL,0o700)]: restore_file(folder,n,p,m)
            reload_units()
            if was_active:
                svc('start'); health()
            raise
    finally:
        if candidate.exists(): candidate.unlink()

def apply_config(cfg, meta=None):
    candidate=temp_file(ROOT); binary=BIN
    try:
        atomic_json(candidate,cfg); check_config(binary,candidate)
        folder=make_backup('config',full=False); was_active=active()
        try:
            os.replace(str(candidate),str(CONFIG))
            if meta is not None: atomic_json(META,meta)
            svc('restart' if was_active else 'start'); health()
            if not was_active: svc('stop')
        except (Exception,KeyboardInterrupt):
            warn('配置应用失败，恢复旧配置: '+str(folder))
            restore_file(folder,'config.json',CONFIG,0o600); restore_file(folder,'metadata.json',META,0o600)
            if was_active: svc('restart'); health()
            else: svc('stop',check=False,quiet=True)
            raise
        log('配置已校验并应用')
    finally:
        if candidate.exists(): candidate.unlink()

def get_host():
    try: default=valid_host(output(['curl','-fsSL','--connect-timeout','4','--max-time','8','https://api.ipify.org']))
    except Abort: default=''
    while True:
        s=ask('节点连接 IP 或 DDNS 域名%s: '%('（默认 '+default+'）' if default else ''),default)
        try: return valid_host(s)
        except Abort as e: warn(e)

def legacy_values():
    result={}
    p=ROOT/'.config_cache'
    if p.exists():
        for line in p.read_text(errors='replace').splitlines():
            k,sep,v=line.partition('=')
            if sep and re.fullmatch(r'[A-Z_]+',k): result[k]=v
    return result

def meta_for_old(cfg):
    cache=legacy_values(); host=cache.get('CUSTOM_IP') or ''
    if host:
        try: host=valid_host(host)
        except Abort: host=''
    if not host: host=get_host()
    suffix=''; names=pathlib.Path('/root/node_names.txt')
    if names.exists(): suffix=names.read_text(errors='replace').strip()
    relay_links={}
    relay=ROOT/'relay_uri.txt'
    if relay.exists():
        for line in relay.read_text(errors='replace').splitlines():
            try:
                p=url.urlsplit(line.strip()); q=url.parse_qs(p.query)
                if p.scheme=='vless' and p.username and p.hostname and p.port: relay_links[(p.username,p.port)]={'host':p.hostname,'name':decode_pct(p.fragment),'public_key':q.get('pbk',[''])[0]}
            except (ValueError,Abort): continue
    nodes={}
    for i in cfg['inbounds']:
        tag=i['tag']; t=i['type']; legacy_label={'shadowsocks':'ss','hysteria2':'hy2','tuic':'tuic','vless':'reality'}.get(t,tag)
        n={'host':host,'name':legacy_label+suffix}
        if t=='vless':
            u=(i.get('users') or [{}])[0].get('uuid')
            if (u,i.get('listen_port')) in relay_links: n.update(relay_links[(u,i['listen_port'])])
            n['public_key']=reality_public(i['tls']['reality']['private_key'])
        if t in TLS_TYPES:
            tls=i.get('tls',{}); n['sni']=tls.get('server_name') or cache.get('TLS_SNI') or 'www.bing.com'; n['self_signed']=cert_self_signed(tls.get('certificate_path'))
        nodes[tag]=n
    return {'schema':2,'nodes':nodes}

def reality_public(private):
    key=unb64(private)
    if len(key)!=32: raise Abort('Reality 私钥长度无效')
    # PKCS#8 X25519 raw 32-byte private key; derive public key without rotating credentials.
    pkcs8=bytes.fromhex('302e020100300506032b656e04220420')+key
    der=run(['openssl','pkey','-inform','DER','-pubout','-outform','DER'],capture=True,data=pkcs8).stdout
    prefix=bytes.fromhex('302a300506032b656e032100')
    if not der.startswith(prefix) or len(der)!=len(prefix)+32: raise Abort('无法导出 Reality 公钥')
    return b64(der[len(prefix):])

def cert_self_signed(path):
    if not path: return False
    text=output(['openssl','x509','-in',path,'-noout','-subject','-issuer','-nameopt','RFC2253'])
    parts={k.strip():v.strip() for k,v in (line.split('=',1) for line in text.splitlines() if '=' in line)}
    return bool(parts.get('subject')) and parts.get('subject')==parts.get('issuer')

def tls_fields(tag,host,typ):
    while True:
        sni=ask('证书域名 / IP（默认 '+host+'）: ',host)
        try: sni=valid_host(sni); break
        except Abort as e: warn(e)
    mode=ask('TLS 证书：1) 自签证书  2) 用户提供证书 [2]: ','2')
    if mode not in ('1','2'): raise Abort('未知证书方式')
    if mode=='1':
        if typ=='naive' and not yes('NaiveProxy 自签证书仅建议实验使用，客户端须导入证书信任，继续？'): raise Abort('已取消')
        certdir=ROOT/'certs-v2'; certdir.mkdir(parents=True,exist_ok=True)
        folder=pathlib.Path(tempfile.mkdtemp(prefix=tag+'-',dir=str(certdir)))
        cert=folder/'fullchain.pem'; key=folder/'privkey.pem'; cnf=folder/'openssl.cnf'
        try: ipaddress.ip_address(sni); san='IP:'+sni
        except ValueError: san='DNS:'+sni
        cnf.write_text('[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN='+sni+'\n[ext]\nsubjectAltName='+san+'\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n')
        run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','365','-keyout',key,'-out',cert,'-config',cnf],capture=True); cnf.unlink()
        selfsigned=True
    else:
        cert=pathlib.Path(ask('证书完整链 PEM 的绝对路径: ')); key=pathlib.Path(ask('私钥 PEM 的绝对路径: '))
        if not cert.is_absolute() or not key.is_absolute() or not cert.is_file() or not key.is_file(): raise Abort('证书或私钥文件不存在')
        selfsigned=cert_self_signed(cert)
        if selfsigned and typ=='naive' and not yes('该证书为自签证书，只建议实验使用，继续？'): raise Abort('已取消')
    run(['openssl','x509','-in',cert,'-checkend','0','-noout'])
    a=output(['openssl','x509','-in',cert,'-pubkey','-noout']); b=output(['openssl','pkey','-in',key,'-passin','pass:','-pubout'])
    if a!=b: raise Abort('证书和私钥不匹配')
    # OpenSSL x509 -checkhost/-checkip output is checked explicitly (older versions lack the flag).
    try: ipaddress.ip_address(sni); checkflag='-checkip'
    except ValueError: checkflag='-checkhost'
    match=output(['openssl','x509','-in',cert,'-noout',checkflag,sni])
    if 'does match certificate' not in match: raise Abort('证书与所选域名/IP 不匹配（需要支持 checkhost 的 OpenSSL）')
    tls={'enabled':True,'server_name':sni,'certificate_path':str(cert),'key_path':str(key)}
    if typ in ('hysteria2','tuic'): tls['alpn']=['h3']
    return tls,{'sni':sni,'self_signed':selfsigned}

def choose_protocols(multi=True):
    for idx,(_,n,_) in enumerate(PROTOCOLS,1): print('%d) %s'%(idx,n))
    vals=ask('请选择协议编号%s: '%('（空格分隔多选）' if multi else '')).split()
    if not vals or any(not v.isdigit() or not 1<=int(v)<=len(PROTOCOLS) for v in vals) or (not multi and len(vals)!=1): raise Abort('协议选项无效')
    return [PROTOCOLS[i-1] for i in dict.fromkeys(map(int,vals))]

def create_inbound(cfg, meta, proto, binary, host, name):
    typ,label,stem=proto; tag=new_tag(cfg,stem); i={'type':typ,'tag':tag,'listen':'::'}
    n={'host':host,'name':name or label+'-'+tag}
    if typ=='naive':
        network=ask('Naive 监听：1) HTTP/2(TCP)  2) QUIC(UDP)  3) 两者 [1]: ','1')
        if network not in ('1','2','3'): raise Abort('网络类型无效')
        if network!='3': i['network']='tcp' if network=='1' else 'udp'
    envkey={'shadowsocks':'SS','hysteria2':'HY2','tuic':'TUIC','vless':'REALITY','anytls':'ANYTLS','snell':'SNELL','naive':'NAIVE','trojan':'TROJAN'}[typ]
    override=os.environ.get('SINGBOX_PORT_'+envkey) if tag==stem else None
    if override:
        i['listen_port']=port_number(override)
        if not port_available(cfg,i['listen_port'],networks(i)): raise Abort('环境变量指定端口已占用: '+str(i['listen_port']))
    else: i['listen_port']=choose_port(cfg,networks(i))
    password=secrets.token_urlsafe(24)
    if typ=='shadowsocks':
        method=ask('SS 加密：1) 2022-blake3-aes-128-gcm  2) aes-128-gcm [1]: ','1')
        if method not in ('1','2'): raise Abort('加密方法无效')
        i.update(method='2022-blake3-aes-128-gcm' if method=='1' else 'aes-128-gcm',password=base64.b64encode(secrets.token_bytes(16)).decode() if method=='1' else password)
    elif typ=='vless':
        sni=valid_host(ask('Reality SNI [addons.mozilla.org]: ','addons.mozilla.org'))
        keys=output([binary,'generate','reality-keypair']); fields={}
        for line in keys.splitlines():
            parts=line.split()
            if len(parts)>=2: fields[parts[0].rstrip(':')]=parts[-1]
        private=fields.get('PrivateKey',''); public=fields.get('PublicKey','')
        if not private or not public or reality_public(private)!=public.rstrip('='): raise Abort('Reality 密钥生成失败')
        sid=secrets.token_hex(8)
        i['users']=[{'uuid':str(uuid.uuid4()),'flow':'xtls-rprx-vision'}]
        i['tls']={'enabled':True,'server_name':sni,'reality':{'enabled':True,'handshake':{'server':sni,'server_port':443},'private_key':private,'short_id':[sid]}}
        n.update(public_key=public,sni=sni)
    elif typ=='snell':
        version=ask('Snell 入站版本：5（兼容 v4 客户端）/ 6 [6]: ','6')
        if version not in ('5','6'): raise Abort('Snell 版本不支持')
        i.update(version=int(version),psk=password)
    else:
        if typ=='tuic': i['users']=[{'uuid':str(uuid.uuid4()),'password':password}]; i['congestion_control']='bbr'
        elif typ=='naive': i['users']=[{'username':'sb-'+secrets.token_hex(4),'password':password}]
        else: i['users']=[{'password':password}]
        i['tls'],tmeta=tls_fields(tag,host,typ); n.update(tmeta)
    cfg['inbounds'].append(i); meta.setdefault('nodes',{})[tag]=n
    return tag

def quote(v): return url.quote(str(v),safe='')
def node_links(i,n):
    host=n['host']; h=host_uri(host); port=i['listen_port']; tag=i['tag']; label=quote(n.get('name',tag)); typ=i['type']; tls=i.get('tls',{}); users=i.get('users') or [{}]; u=users[0]; q=url.urlencode
    sni=tls.get('server_name') or n.get('sni') or host
    insecure='1' if n.get('self_signed') else '0'
    if typ=='shadowsocks':
        raw=i['method']+':'+i['password']; plain=quote(raw); standard=b64(raw.encode());
        links=['ss://%s@%s:%s#%s'%(plain,h,port,label),'ss://%s@%s:%s#%s'%(standard,h,port,label)]
        if i['method'].startswith('2022-'): links.insert(0,'ss://%s:%s@%s:%s#%s'%(quote(i['method']),quote(i['password']),h,port,label))
        return links
    if typ=='vless':
        r=tls.get('reality',{}); pub=reality_public(r['private_key'])
        return ['vless://%s@%s:%s?%s#%s'%(u['uuid'],h,port,q({'encryption':'none','flow':u.get('flow',''),'security':'reality','sni':sni,'fp':'chrome','pbk':pub,'sid':r['short_id'][0]}),label)]
    if typ=='hysteria2': return ['hy2://%s@%s:%s/?%s#%s'%(quote(u['password']),h,port,q({'sni':sni,'alpn':'h3','insecure':insecure}),label)]
    if typ=='tuic': return ['tuic://%s:%s@%s:%s/?%s#%s'%(u['uuid'],quote(u['password']),h,port,q({'congestion_control':i.get('congestion_control','bbr'),'alpn':'h3','sni':sni,'insecure':insecure}),label)]
    if typ in ('anytls','trojan'):
        query={'sni':sni,'security':'tls','insecure':insecure,'allowInsecure':insecure}
        return ['%s://%s@%s:%s?%s#%s'%(typ,quote(u['password']),h,port,q(query),label)]
    if typ=='snell':
        v=4 if i['version']==5 else 6
        return ['Snell 客户端参数（无通用 URI）: '+json.dumps({'type':'snell','server':host,'server_port':port,'version':v,'psk':i['psk']},ensure_ascii=False)]
    if typ=='naive':
        client={'type':'naive','server':host,'server_port':port,'username':u['username'],'password':u['password'],'quic':i.get('network')=='udp','tls':{'enabled':True,'server_name':sni}}
        if n.get('self_signed'):
            # Naive outbound does not accept generic insecure; trust the specific certificate.
            p=pathlib.Path(tls['certificate_path']); client['tls']['certificate']=p.read_text().splitlines()
        out=['NaiveProxy 客户端参数: '+json.dumps(client,ensure_ascii=False)]
        if not n.get('self_signed') and host==sni:
            schemes=['naive+https','naive+quic'] if not i.get('network') else ['naive+quic' if i['network']=='udp' else 'naive+https']
            out.extend('%s://%s:%s@%s:%s#%s'%(s,quote(u['username']),quote(u['password']),h,port,label) for s in schemes)
        elif n.get('self_signed'): out.append('自签证书请复制到客户端信任配置；不要使用忽略验证方式。')
        else: out.append('连接地址与证书域名不同，请使用带 server_name 的客户端参数。')
        return out
    return ['未集成该入站的分享格式: '+tag]

def show_nodes(cfg,meta):
    for i in cfg['inbounds']:
        print('\n=== %s (%s) ==='%(i['tag'],NAMES.get(i['type'],i['type'])))
        n=meta.get('nodes',{}).get(i['tag'])
        if not n: warn('缺少该节点元数据，请使用原客户端参数'); continue
        try:
            for link in node_links(i,n): print(link)
        except (KeyError,Abort,OSError) as e: warn('无法生成此节点链接: '+str(e))

def choose_item(items,title,labels=None,multi=False):
    if not items: raise Abort('没有可选项目')
    print(title)
    for k,item in enumerate(items,1): print('%d) %s'%(k,labels(item) if labels else item))
    vals=ask('请输入编号%s，0 返回: '%('（空格分隔多选）' if multi else '')).split()
    if vals==['0']: raise Abort('已取消')
    if not vals or any(not v.isdigit() or not 1<=int(v)<=len(items) for v in vals) or (not multi and len(vals)!=1): raise Abort('无效选项')
    result=[items[i-1] for i in dict.fromkeys(map(int,vals))]
    return result if multi else result[0]

def select_out(cfg,exclude=None): return choose_item([o for o in cfg['outbounds'] if o['tag']!=exclude],'选择目标出站',lambda o:'%s (%s)'%(o['tag'],o['type']))['tag']
def select_in(cfg,multi=False): return choose_item(cfg['inbounds'],'选择入站',lambda i:'%s (%s:%s)'%(i['tag'],i['type'],i.get('listen_port')),multi)

def confirm_custom(cfg):
    if nonplain_route_warning(cfg) and not yes('存在自定义路由，前面的匹配规则可能优先于脚本绑定，保留这些规则并继续？'): raise Abort('已取消')

def route_manage():
    while True:
        cfg=migrate_config(read_json(CONFIG)); meta=read_json(META)
        print('\n========== 路由管理 ==========\n1) 查看绑定\n2) 添加 SS 出站\n3) 修改 SS 出站\n4) 删除出站\n5) 绑定/修改单个入站\n6) 批量绑定入站\n7) 解除绑定（恢复直连）\n8) 新增线路机入站并绑定出站\n9) 单条线路更换落地机 SS 链接\n0) 返回')
        opt=ask('请选择: ')
        if opt=='0': return
        try:
            if opt=='1':
                print('入站标签\t协议\t端口\t脚本绑定/默认出站')
                for i in cfg['inbounds']: print('%s\t%s\t%s\t%s'%(i['tag'],i['type'],i.get('listen_port','-'),bound_target(cfg,i['tag'])))
                if nonplain_route_warning(cfg): warn('存在自定义规则，实际流量可能匹配其他出站')
            elif opt=='2':
                tag=new_tag(cfg,'landing-out'); cfg['outbounds'].append(parse_ss_link(ask('落地机 SS 链接: '),tag)); apply_config(cfg)
            elif opt=='3':
                old=choose_item([o for o in cfg['outbounds'] if o['type']=='shadowsocks'],'选择要修改的 SS 出站',lambda o:o['tag']+' '+o.get('server',''))
                uses=[i['tag'] for i in cfg['inbounds'] if bound_target(cfg,i['tag'])==old['tag']]
                if not yes('修改出站将影响其所有绑定入站 (%s)，仅修改单条线路请先新增出站后重新绑定。继续？'%(', '.join(uses) or '无')): continue
                new=parse_ss_link(ask('新的 SS 链接: '),old['tag']); cfg['outbounds']=[{**o,**new} if o['tag']==old['tag'] else o for o in cfg['outbounds']]; apply_config(cfg)
            elif opt=='4':
                tag=select_out(cfg,direct_tag(cfg)); replacement=select_out(cfg,tag)
                if yes('删除 %s，相关入站及默认路由迁移到 %s，不删除入站，确认？'%(tag,replacement)): apply_config(delete_outbound_config(cfg,tag,replacement))
            elif opt in ('5','6','7'):
                confirm_custom(cfg); selected=select_in(cfg,multi=opt!='5'); selected=selected if isinstance(selected,list) else [selected]
                target=direct_tag(cfg) if opt=='7' else select_out(cfg)
                apply_config(bind_config(cfg,[i['tag'] for i in selected],target))
            elif opt=='8':
                confirm_custom(cfg); proto=choose_protocols(False)[0]; host=get_host(); name=ask('节点名称（可空）: '); target=select_out(cfg)
                tag=create_inbound(cfg,meta,proto,BIN,host,name); cfg=bind_config(cfg,[tag],target); apply_config(cfg,meta); show_nodes({'inbounds':[next(i for i in cfg['inbounds'] if i['tag']==tag)]},meta)
            elif opt=='9':
                confirm_custom(cfg); inbound=select_in(cfg); tag=new_tag(cfg,'landing-out')
                cfg['outbounds'].append(parse_ss_link(ask('该线路新的落地机 SS 链接: '),tag))
                apply_config(bind_config(cfg,[inbound['tag']],tag))
                log('仅该入站已切换；原共享出站保留')
            else: warn('无效选项')
        except (Abort,ValueError,OSError,KeyError) as e: warn(e)

def generate_relay(cfg,meta):
    if not any(i['type']=='shadowsocks' for i in cfg['inbounds']):
        if not yes('本机未部署 SS，是否新增 SS 入站并绑定直连作为落地机？'): return
        cfg=copy.deepcopy(cfg); meta=copy.deepcopy(meta)
        tag=create_inbound(cfg,meta,PROTOCOLS[0],BIN,get_host(),ask('SS 节点名称（可空）: '))
        cfg=bind_config(cfg,[tag],direct_tag(cfg)); apply_config(cfg,meta)
    i=choose_item([i for i in cfg['inbounds'] if i['type']=='shadowsocks'],'选择作为落地机的 SS 入站',lambda i:i['tag'])
    if bound_target(cfg,i['tag'])!=direct_tag(cfg):
        if not yes('此 SS 入站并非直连，生成的线路机可能形成额外中转，请确认不存在路由环路，继续？'): return
    n=meta['nodes'][i['tag']]
    outbound={'type':'shadowsocks','tag':'landing-out','server':n['host'],'server_port':i['listen_port'],'method':i['method'],'password':i['password']}
    body=panel_bytes().split(b'\n',1)
    payload=b64(json.dumps(outbound).encode())
    content=body[0]+b'\nexport SB_RELAY_PAYLOAD='+shlex.quote(payload).encode()+b'\n'+body[1]
    fd, filename=tempfile.mkstemp(prefix='relay-install-',suffix='.sh',dir=str(ROOT)); os.close(fd)
    path=pathlib.Path(filename)
    atomic_bytes(path,content,0o600)
    run(['bash','-n',path]); log('线路机脚本已生成: '+str(path)); warn('含落地机密码，请安全传输后在线路机运行 bash 文件名；勿公开上传。')
    if yes('是否在终端显示脚本内容（含密码）？'): print(path.read_text())

def edit_config():
    candidate=temp_file(ROOT,'edit-')
    try:
        shutil.copyfile(str(CONFIG),str(candidate)); editor=shlex.split(os.environ.get('EDITOR','nano' if shutil.which('nano') else 'vi'))
        run(editor+[candidate]); cfg=migrate_config(read_json(candidate)); apply_config(cfg)
    finally:
        if candidate.exists(): candidate.unlink()

def update_core():
    cfg=migrate_config(read_json(CONFIG)); meta=read_json(META)
    with tempfile.TemporaryDirectory(prefix='singbox-core-') as td:
        binary=download_core(pathlib.Path(td)); install_transaction(cfg,meta,binary)
    log('稳定版更新完成')

def uninstall():
    if not yes('卸载脚本管理的 sing-box 内核、服务与 sb 面板，保留配置和备份？'): return False
    folder=make_backup('uninstall'); svc('stop'); enable(False)
    for p in (UNIT,PANEL,BIN):
        if p.exists(): p.unlink()
    reload_units(); log('已卸载；配置与备份保留在 '+str(ROOT)); return True

def menu():
    while True:
        cfg=read_json(CONFIG); meta=read_json(META)
        print('\n========== Sing-box 管理面板 (sb) ==========')
        actions=[('查看协议链接',lambda:show_nodes(cfg,meta)),('查看配置文件路径',lambda:print(CONFIG)),('编辑配置文件',edit_config)]
        for inbound in cfg['inbounds']:
            if inbound['type'] not in NAMES: continue
            tag=inbound['tag']
            def reset(tag=tag):
                c=read_json(CONFIG); i=next(x for x in c['inbounds'] if x['tag']==tag); i['listen_port']=choose_port(c,networks(i),tag); apply_config(c); show_nodes({'inbounds':[i]},read_json(META))
            actions.append(('重置 %s 端口 (%s)'%(NAMES[inbound['type']],tag),reset))
        actions.extend([('启动服务',lambda:svc('start')),('停止服务',lambda:svc('stop')),('重启服务',lambda:svc('restart')),('查看状态',lambda:svc('status',check=False)),('更新 sing-box',update_core),('路由管理',route_manage),('生成线路机脚本(出口为本机 SS)',lambda:generate_relay(cfg,meta)),('卸载 sing-box',uninstall)])
        for k,(label,_) in enumerate(actions,1): print('%d) %s'%(k,label))
        print('0) 退出')
        opt=ask('请输入选项: ')
        if opt=='0': return
        if not opt.isdigit() or not 1<=int(opt)<=len(actions): warn('无效选项'); continue
        try:
            if actions[int(opt)-1][1]() is True: return
        except (Abort,ValueError,OSError,KeyError) as e: warn(e)

def reuse_existing_nodes(prompt):
    # Only these installation prompts treat N as a request for a fresh deployment.
    while True:
        answer=ask(prompt + '（N=全新安装，不沿用原节点） (y/N): ', 'n').lower()
        if answer in ('y','n'): return answer=='y'
        warn('请输入 y 或 n')


def deploy():
    if CONFIG.is_symlink(): raise Abort('配置文件是符号链接，拒绝自动替换，请先人工确认')
    if CONFIG.exists():
        if META.exists() and BIN.exists():
            log('已部署 V2.0，进入管理面板'); menu(); return
        if META.exists():
            if reuse_existing_nodes('检测到保留的 V2.0 配置，使用原节点信息重新安装？'):
                cfg=migrate_config(read_json(CONFIG)); meta=read_json(META)
                with tempfile.TemporaryDirectory(prefix='singbox-core-') as td:
                    core=download_core(pathlib.Path(td)); install_transaction(cfg,meta,core,fresh=not UNIT.exists())
                log('重新安装完成，节点信息保留'); show_nodes(cfg,meta); return
        elif reuse_existing_nodes('检测到旧版配置：保留节点凭据、端口、证书及路由并迁移？'):
            cfg=migrate_config(read_json(CONFIG)); meta=meta_for_old(cfg)
            with tempfile.TemporaryDirectory(prefix='singbox-core-') as td:
                core=download_core(pathlib.Path(td)); install_transaction(cfg,meta,core)
            log('旧版迁移完成，原有节点凭据未重新生成'); show_nodes(cfg,meta); return
        # N: fall through, keep old files and service until the validated install transaction.
        log('已选择全新安装；新配置校验通过后将备份原配置，原节点信息不自动沿用')
    elif UNIT.exists() or active():
        # Refuse to overwrite an existing service without a configuration.
        raise Abort('存在 sing-box 服务但无预期配置，请人工检查')
    deploy_fresh()


def deploy_fresh():
    payload=os.environ.get('SB_RELAY_PAYLOAD','')
    print('========== Sing-box 多协议一键部署 ==========' )
    mode='2' if payload else ask('1) 落地机部署\n2) 线路机部署\n0) 退出\n请选择: ')
    if mode=='0':
        log('已取消安装，原配置未修改'); return
    if mode not in ('1','2'): raise Abort('无效安装模式')
    protos=choose_protocols(); host=get_host(); name=ask('节点名称后缀（可空）: ')
    cfg=base_config(); meta={'schema':2,'nodes':{}}
    if mode=='2':
        if payload:
            embedded=json.loads(unb64(payload).decode()); link='ss://'+quote(embedded['method']+':'+embedded['password'])+'@'+host_uri(embedded['server'])+':'+str(embedded['server_port']); out=parse_ss_link(link,'landing-out')
        else: out=parse_ss_link(ask('落地机 SS 链接: '),'landing-out')
        cfg['outbounds'].append(out)
    with tempfile.TemporaryDirectory(prefix='singbox-core-') as td:
        core=download_core(pathlib.Path(td))
        for p in protos:
            label={'shadowsocks':'ss','hysteria2':'hy2','tuic':'tuic','vless':'reality'}.get(p[0],p[0])+('-'+name if name else '')
            tag=create_inbound(cfg,meta,p,core,host,label)
            if mode=='2': cfg=bind_config(cfg,[tag],'landing-out')
        install_transaction(cfg,meta,core,fresh=True)
    log('部署完成；输入 sb 管理'); show_nodes(cfg,meta)

class SelfTests(unittest.TestCase):
    def test_reuse_existing_nodes_prompt(self):
        with mock.patch('builtins.input',side_effect=['invalid','N']), mock.patch.object(sys.modules[__name__],'warn') as warning:
            self.assertFalse(reuse_existing_nodes('恢复？')); warning.assert_called_once()
        with mock.patch('builtins.input',return_value='Y'):
            self.assertTrue(reuse_existing_nodes('恢复？'))
        with mock.patch('builtins.input',return_value=''):
            self.assertFalse(reuse_existing_nodes('恢复？'))

    def test_decline_reuse_enters_fresh_deploy(self):
        for v2 in (True,False):
            with self.subTest(v2=v2), tempfile.TemporaryDirectory() as td:
                root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; unit=root/'service'; binary=root/'core'
                old=base_config(); old['inbounds']=[{'tag':'old','type':'shadowsocks','listen_port':12345,'password':'old-secret'}]
                atomic_json(conf,old)
                if v2: atomic_json(meta,{'schema':2,'nodes':{'old':{}}})
                # A legacy service or leftover V2 service must not trigger the no-config guard.
                unit.write_text('existing service')
                def inspect_candidate(cfg,metadata,core,fresh=False):
                    self.assertTrue(fresh); self.assertEqual(read_json(conf),old)
                    self.assertEqual([i['tag'] for i in cfg['inbounds']],['ss-in'])
                    self.assertNotEqual(cfg['inbounds'][0]['password'],'old-secret')
                    self.assertEqual(set(metadata['nodes']),{'ss-in'})
                with mock.patch.multiple(sys.modules[__name__],CONFIG=conf,META=meta,UNIT=unit,BIN=binary), mock.patch.dict(os.environ,{},clear=True), mock.patch('builtins.input',side_effect=['N','1','1','example.org','','23456','2']) as prompts, mock.patch.object(sys.modules[__name__],'download_core',return_value=binary), mock.patch.object(sys.modules[__name__],'listener_ports',return_value=set()), mock.patch.object(sys.modules[__name__],'active') as is_active, mock.patch.object(sys.modules[__name__],'install_transaction',side_effect=inspect_candidate) as install, mock.patch.object(sys.modules[__name__],'show_nodes'), mock.patch.object(sys.modules[__name__],'migrate_config') as migrate:
                    deploy(); install.assert_called_once(); migrate.assert_not_called(); is_active.assert_not_called()
                    self.assertEqual(prompts.call_count,7)
                self.assertEqual(read_json(conf),old)

    def test_accept_reuse_preserves_nodes(self):
        for v2 in (True,False):
            with self.subTest(v2=v2), tempfile.TemporaryDirectory() as td:
                root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; binary=root/'core'; unit=root/'unit'
                old=base_config(); atomic_json(conf,old); old_meta={'schema':2,'nodes':{'old':{}}}
                if v2: atomic_json(meta,old_meta)
                with mock.patch.multiple(sys.modules[__name__],CONFIG=conf,META=meta,BIN=binary,UNIT=unit), mock.patch('builtins.input',return_value='y'), mock.patch.object(sys.modules[__name__],'download_core',return_value=binary), mock.patch.object(sys.modules[__name__],'meta_for_old',return_value=old_meta), mock.patch.object(sys.modules[__name__],'install_transaction') as install, mock.patch.object(sys.modules[__name__],'show_nodes'), mock.patch.object(sys.modules[__name__],'deploy_fresh') as fresh:
                    deploy(); fresh.assert_not_called()
                    if v2: install.assert_called_once_with(old,old_meta,binary,fresh=True)
                    else: install.assert_called_once_with(old,old_meta,binary)

    def test_decline_then_cancel_keeps_config(self):
        for v2 in (True,False):
            with self.subTest(v2=v2), tempfile.TemporaryDirectory() as td:
                root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; old=base_config(); atomic_json(conf,old)
                if v2: atomic_json(meta,{'schema':2,'nodes':{}})
                before=conf.read_bytes(); meta_before=meta.read_bytes() if v2 else None
                with mock.patch.multiple(sys.modules[__name__],CONFIG=conf,META=meta,BIN=root/'bin',UNIT=root/'unit'), mock.patch.dict(os.environ,{},clear=True), mock.patch('builtins.input',side_effect=['n','0']), mock.patch.object(sys.modules[__name__],'download_core') as download, mock.patch.object(sys.modules[__name__],'install_transaction') as install:
                    deploy(); download.assert_not_called(); install.assert_not_called()
                self.assertEqual(conf.read_bytes(),before); self.assertEqual(meta.read_bytes() if meta.exists() else None,meta_before)

    def test_orphan_service_guard_remains(self):
        with tempfile.TemporaryDirectory() as td:
            root=pathlib.Path(td); unit=root/'service'; unit.touch()
            with mock.patch.multiple(sys.modules[__name__],CONFIG=root/'config.json',META=root/'meta.json',BIN=root/'bin',UNIT=unit), mock.patch.object(sys.modules[__name__],'deploy_fresh') as fresh:
                with self.assertRaisesRegex(Abort,'无预期配置'): deploy()
                fresh.assert_not_called()

    def test_fresh_install_rollback_with_retained_config(self):
        with tempfile.TemporaryDirectory() as td:
            root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; unit=root/'service'; binary=root/'bin'; panel=root/'sb'; candidate=root/'downloaded-core'
            old=base_config(); old_meta={'schema':2,'nodes':{'old':{}}}; atomic_json(conf,old); atomic_json(meta,old_meta); candidate.write_bytes(b'new core')
            # A leftover exact V2 service definition is allowed when the old core is missing.
            with mock.patch.multiple(sys.modules[__name__],ROOT=root,CONFIG=conf,META=meta,BACKUPS=root/'backups',UNIT=unit,BIN=binary,PANEL=panel,FAMILY='alpine'), mock.patch.object(sys.modules[__name__],'check_config'), mock.patch.object(sys.modules[__name__],'panel_bytes',return_value=b'new panel'), mock.patch.object(sys.modules[__name__],'active',return_value=False), mock.patch.object(sys.modules[__name__],'enabled',return_value=False), mock.patch.object(sys.modules[__name__],'svc'), mock.patch.object(sys.modules[__name__],'enable'), mock.patch.object(sys.modules[__name__],'reload_units'), mock.patch.object(sys.modules[__name__],'health',side_effect=Abort('模拟新服务启动失败')):
                original_unit=service_definition(); unit.write_bytes(original_unit)
                new=base_config(); new['inbounds']=[{'tag':'new'}]
                with self.assertRaisesRegex(Abort,'模拟新服务启动失败'): install_transaction(new,{'new':True},candidate,fresh=True)
                self.assertEqual(read_json(conf),old); self.assertEqual(read_json(meta),old_meta); self.assertEqual(unit.read_bytes(),original_unit)
                self.assertFalse(binary.exists()); self.assertFalse(panel.exists())
                folders=list((root/'backups').glob('deploy-*')); self.assertEqual(len(folders),1); self.assertEqual(read_json(folders[0]/'config.json'),old)

    def test_migration_preserves(self):
        old={'inbounds':[{'type':'vless','tag':'vless-in','listen_port':12345,'sniff':True,'users':[{'uuid':'unchanged'}],'tls':{'reality':{'private_key':'unchanged'}}}], 'outbounds':[{'type':'shadowsocks','tag':'landing-out','password':'p'}], 'route':{'rules':[{'inbound':'vless-in','outbound':'landing-out'}]}}
        c=migrate_config(old); self.assertEqual(c['inbounds'][0]['users'],old['inbounds'][0]['users']); self.assertEqual(c['inbounds'][0]['tls'],old['inbounds'][0]['tls']); self.assertTrue(old['inbounds'][0]['sniff']); self.assertEqual(c['route']['rules'][0]['action'],'sniff'); self.assertEqual(c['route']['final'],'landing-out'); self.assertEqual(c,migrate_config(c))
    def test_shared_binding(self):
        c=base_config(); c['inbounds']=[{'type':'vless','tag':'a'},{'type':'tuic','tag':'b'}]; c['outbounds'].append({'type':'shadowsocks','tag':'land'}); c=bind_config(c,['a','b'],'land'); self.assertEqual(bound_target(c,'a'),'land'); self.assertEqual(bound_target(c,'b'),'land'); c=bind_config(c,['a'],'direct-out'); self.assertEqual(bound_target(c,'a'),'direct-out'); self.assertEqual(bound_target(c,'b'),'land'); c=delete_outbound_config(c,'land','direct-out'); self.assertEqual(len(c['inbounds']),2); self.assertEqual(bound_target(c,'b'),'direct-out')
    def test_custom_rules_preserved(self):
        c=base_config(); c['inbounds']=[{'tag':'a'}]; c['outbounds'].append({'type':'shadowsocks','tag':'land'}); custom={'domain_suffix':['example.com'],'action':'route','outbound':'land'}; c['route']['rules']=[custom]; d=bind_config(c,['a'],'direct-out'); self.assertEqual(d['route']['rules'][0],custom); self.assertRaises(Abort,delete_outbound_config,d,'land','direct-out')
    def test_ss_links(self):
        raw='aes-128-gcm:a+b/c=='; cases=['ss://'+quote(raw)+'@[2001:db8::1]:443#x','ss://'+b64(raw.encode())+'@example.org:443','ss://'+b64((raw+'@example.org:443').encode())];
        for link in cases: self.assertEqual(parse_ss_link(link,'x')['password'],'a+b/c==')
        self.assertRaises(Abort,parse_ss_link,'ss://bad@example.org:443','x')
    def test_port(self):
        c=base_config(); c['inbounds']=[{'tag':'a','type':'tuic','listen_port':4444}]; occupied={'tcp':set(),'udp':{4444,5555}}; self.assertTrue(port_available(c,4444,{'tcp'},occupied=occupied)); self.assertFalse(port_available(c,4444,{'udp'},occupied=occupied)); self.assertTrue(port_available(c,4444,{'udp'},'a',occupied)); self.assertFalse(port_available(c,5555,{'udp'},occupied=occupied)); self.assertRaises(Abort,port_number,'65536')
    def test_release(self):
        r={'tag_name':'v1.14.6','draft':False,'prerelease':False}; self.assertEqual(release_version(r),(1,14,6)); self.assertRaises(Abort,release_version,{**r,'prerelease':True}); self.assertRaises(Abort,release_version,{**r,'tag_name':'v1.15.0-alpha.1'})
    def test_config_transaction_rollback(self):
        with tempfile.TemporaryDirectory() as td:
            root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; backups=root/'backups'; fake=root/'binary'; unit=root/'service'; panel=root/'sb'
            old=base_config(); old['inbounds']=[{'tag':'a'}]; atomic_json(conf,old); atomic_json(meta,{'old':True}); new=copy.deepcopy(old); new['inbounds'][0]['listen_port']=1234
            with mock.patch.multiple(sys.modules[__name__],ROOT=root,CONFIG=conf,META=meta,BACKUPS=backups,BIN=fake,UNIT=unit,PANEL=panel), mock.patch.object(sys.modules[__name__],'check_config'), mock.patch.object(sys.modules[__name__],'active',return_value=True), mock.patch.object(sys.modules[__name__],'svc',side_effect=[Abort('模拟服务启动失败'),None]), mock.patch.object(sys.modules[__name__],'health'):
                with self.assertRaises(Abort): apply_config(new,{'new':True})
                self.assertEqual(read_json(conf),old); self.assertEqual(read_json(meta),{'old':True})
    def test_invalid_candidate_no_change(self):
        with tempfile.TemporaryDirectory() as td:
            root=pathlib.Path(td); conf=root/'config.json'; meta=root/'meta.json'; old=base_config(); atomic_json(conf,old)
            with mock.patch.multiple(sys.modules[__name__],ROOT=root,CONFIG=conf,META=meta,BIN=root/'bin'), mock.patch.object(sys.modules[__name__],'check_config',side_effect=Abort('模拟非法配置')), mock.patch.object(sys.modules[__name__],'make_backup') as backup:
                with self.assertRaises(Abort): apply_config({'invalid':True})
                self.assertEqual(read_json(conf),old); backup.assert_not_called()
    def test_rebuild_launcher(self):
        with mock.patch.object(sys.modules[__name__],'SOURCE',pathlib.Path('/nonexistent/singbox-source')):
            content=panel_bytes()
        with tempfile.TemporaryDirectory() as td:
            path=pathlib.Path(td)/'sb'; path.write_bytes(content); run(['bash','-n',path]); compile(content.split(b"<<'PY_ENGINE'\n",1)[1].rsplit(b'\nPY_ENGINE\n',1)[0],str(path),'exec')
    def test_all_protocol_shapes(self):
        c=base_config(); m={'nodes':{}}
        key=b64(bytes.fromhex('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a')); pub=reality_public(key)
        prompts={'SS 加密':'1','Reality SNI':'example.org','Snell 入站':'6','Naive 监听':'3'}
        def response(prompt, default=None): return next((v for k,v in prompts.items() if prompt.startswith(k)),default)
        with mock.patch.object(sys.modules[__name__],'ask',side_effect=response), mock.patch.object(sys.modules[__name__],'choose_port',side_effect=range(20001,20009)), mock.patch.object(sys.modules[__name__],'output',return_value='PrivateKey: '+key+'\nPublicKey: '+pub), mock.patch.object(sys.modules[__name__],'tls_fields',return_value=({'enabled':True,'certificate_path':'/test/cert','key_path':'/test/key'}, {'self_signed':False,'sni':'example.org'})):
            for proto in PROTOCOLS: create_inbound(c,m,proto,pathlib.Path('/fake/core'),'example.org','test')
        self.assertEqual([i['type'] for i in c['inbounds']],[p[0] for p in PROTOCOLS]); self.assertEqual(len(m['nodes']),8); self.assertEqual(len({i['tag'] for i in c['inbounds']}),8)
        self.assertEqual(len(unb64(c['inbounds'][0]['password'])),16); self.assertEqual(c['inbounds'][5]['version'],6); self.assertNotIn('network',c['inbounds'][6]); self.assertEqual(c['inbounds'][3]['tls']['reality']['private_key'],key)
    def test_selfsigned_cert(self):
        with tempfile.TemporaryDirectory() as td:
            root=pathlib.Path(td)
            with mock.patch.object(sys.modules[__name__],'ROOT',root), mock.patch.object(sys.modules[__name__],'ask',side_effect=['example.org','1']):
                tls,meta=tls_fields('test-in','example.org','anytls')
            self.assertTrue(meta['self_signed']); self.assertTrue(cert_self_signed(tls['certificate_path'])); self.assertTrue(pathlib.Path(tls['key_path']).is_file())
    def test_reality_public(self):
        if not shutil.which('openssl'): self.skipTest('openssl unavailable')
        self.assertEqual(reality_public(b64(bytes.fromhex('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a'))),b64(bytes.fromhex('8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a')))

def main():
    if ARGS==['--self-test']:
        suite=unittest.defaultTestLoader.loadTestsFromTestCase(SelfTests)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1
    if ARGS: raise Abort('未知参数；使用 --help')
    if os.geteuid()!=0: raise Abort('请以 root 运行')
    lock=open('/run/singbox-sh-v2.lock','a')
    try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except BlockingIOError: raise Abort('另一个 singbox-sh 实例正在运行')
    if SOURCE==PANEL:
        if not CONFIG.exists() or not META.exists() or not BIN.exists(): raise Abort('缺少 V2.0 配置或内核，请运行安装脚本')
        menu()
    else: deploy()
    return 0

if __name__=='__main__':
    try: sys.exit(main())
    except (Abort, OSError, ValueError, KeyError, EOFError, KeyboardInterrupt) as e:
        warn(str(e) or '操作中止'); sys.exit(1)
PY_ENGINE
python3 "$engine" "$0" "$@"
