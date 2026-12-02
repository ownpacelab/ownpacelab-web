"""Build the production Pages artifact from this checkout."""
import argparse
import hashlib
from html import escape
import json
import re
import shutil
import subprocess
from pathlib import Path

project = Path(__file__).resolve().parent.parent
args = argparse.ArgumentParser()
args.add_argument("--sdk", type=Path, required=True, help="Path to the pinned Supabase UMD bundle")
args.add_argument("--output", type=Path, default=project / "site")
options = args.parse_args()
root = options.output.resolve()
source = project / "app"
sdk = options.sdk.read_bytes()
if hashlib.sha256(sdk).hexdigest() != "095640c157e0463ca9676055d983d32d1236ac1f3d33e20b654f741f7d363402":
    raise SystemExit("Supabase SDK checksum does not match the pinned bundle")

(root / "kakao").mkdir(parents=True, exist_ok=True)
shutil.copyfile(project / "legacy-letter.html", root / "legacy-letter.html")
for name in ("home.html", "pilot.html", "attendance.html", "shell.css", "letter-header.js",
             "404.html", "robots.txt", "sitemap.xml"):
    shutil.copyfile(source / name, root / name)
for page in ("classes", "letters", "account", "manage", "create", "privacy", "terms", "refund"):
    shutil.copyfile(source / "home.html", root / (page + ".html"))
revision = subprocess.check_output(["git", "-C", str(project), "rev-parse", "HEAD"], text=True).strip()
(root / "release.json").write_text(json.dumps(dict.fromkeys(("main", "app", "kakao"), revision)) + "\n")

reader = (source / "index.html").read_text()
reader = re.sub(r'<section class="account".*?</section>', "", reader, flags=re.S)
reader = re.sub(r'<script type="module">.*?</script>', "", reader, flags=re.S)
reader = reader.replace('href="./"', 'href="./home.html"')
reader = reader.replace("<head>", '<head>\n<meta name="robots" content="noindex">', 1)
(root / "letter.html").write_text(reader)
(root / "kakao" / "index.html").write_text((source / "kakao.html").read_text().replace("../first-letter/", "../"))
(root / "kakao" / "supabase.js").write_bytes(sdk)

shell = (root / 'home.html').read_text()
# / is the home shell; ?page=letter and ?page=timer links (used across the app) open the reader.
route = """<script>
{
  const current = new URL(location.href);
  if (['letter', 'timer'].includes(current.searchParams.get('page'))) {
    const reader = new URL('./letter.html', current);
    reader.search = current.search;
    reader.hash = current.hash;
    location.replace(reader.href);
  }
}
</script>"""
public_home = shell.replace('<head>', '<head>\n' + route, 1)
public_home = public_home.replace('<meta name="robots" content="noindex">', '', 1)
public_home = public_home.replace('<body>', '<body data-root-home>', 1)
(root / 'index.html').write_text(public_home)

def share_copy(title, description):
    page = re.sub(r"<title>.*?</title>", lambda _: f"<title>{escape(title)}</title>", shell, count=1)
    for attribute, key, value in (("name", "description", description), ("property", "og:title", title),
                                  ("property", "og:description", description)):
        page = re.sub(f'<meta {attribute}="{key}" content="[^"]*">', lambda _:
                      f'<meta {attribute}="{key}" content="{escape(value, quote=True)}">', page, count=1)
    return page


(root / "classes.html").write_text(share_copy("복싱 클래스 | 오운랩", "오운랩 복싱 수업과 첫 수업 체험 일정을 확인해요."))
for slug, name, description in (
    ("self-defense", "호신 복싱", "복싱이 처음인 분도 양재에서 첫 수업을 체험하고 함께 기본기를 익혀요."),
    ("juns-corner", "준코너", "기본기를 익힌 뒤 스파링과 대회 준비를 단계적으로 이어가요."),
    ("boxing-fitness", "복싱피트니스", "복싱 기본 동작을 익히고 온몸을 움직여요."),
    ("own-pace-boxing", "내 페이스 복싱", "자기 페이스에 맞춰 복싱 기본기를 쌓아요."),
):
    (root / f"class-{slug}.html").write_text(share_copy(f"{name} | 오운랩", description))

pilot = root / 'pilot.html'
content = pilot.read_text()
for tag in ('header', 'footer'):
    markup = re.search(r'<'+tag+r' class="site-'+tag+r'">.*?</'+tag+r'>', shell, re.S).group()
    content = content.replace('<!-- site-'+tag+' -->', markup)
pilot.write_text(content)
# The member class view is published as /my-classes; /pilot.html stays as a forwarding page below.
(root / 'my-classes.html').write_text(content)

# The 404 page gets the same header and footer (it sets <base href="/"> so links work at any depth).
missing = root / '404.html'
if missing.exists():
    content = missing.read_text()
    for tag in ('header', 'footer'):
        markup = re.search(r'<'+tag+r' class="site-'+tag+r'">.*?</'+tag+r'>', shell, re.S).group()
        content = content.replace('<!-- site-'+tag+' -->', markup)
    missing.write_text(content)

letter = root / 'letter.html'
content = letter.read_text()
header = re.search(r'<header class="site-header">.*?</header>', shell, re.S).group()
content = re.sub(r'<header>.*?</header>', lambda _: header, content, count=1, flags=re.S)
config = re.search(r"createClient\('([^']+)','([^']+)'", shell)
auth = '<p id="letter-auth-status" role="status"></p><script src="./kakao/supabase.js"></script>'
auth += '<script src="./letter-header.js" data-url="' + config[1] + '" data-key="' + config[2] + '"></script>'
content = content.replace('</body>', auth + '</body>', 1)
content = content.replace('<body>', '<body class="letter-page">', 1)
content = content.replace('class="back" href="./home.html">홈으로', 'class="back" href="./letters.html">복습 레터 목록')
old = "location.pathname.includes('/preview/first-letter/')"
if old in content:
    content = content.replace(old, "/\\/letter(\\.html)?$/.test(location.pathname)", 1)
footer = re.search(r'<footer class="site-footer">.*?</footer>', shell, re.S).group()
footer = re.sub(r'<nav class="mobile-nav".*?</nav>', '', footer, flags=re.S)
content = re.sub(r'<footer>.*?</footer>', lambda _: footer, content, count=1, flags=re.S)
letter.write_text(content)

# ownpacelab.com/timer: the same page, open to everyone and indexable. Pages serves timer.html at /timer.
timer = content.replace('<meta name="robots" content="noindex">\n', '', 1)
timer = re.sub(r'<title>.*?</title>', '<title>라운드 타이머 | 오운랩</title>', timer, count=1)
description = '복싱 3분 라운드 타이머. 라운드 사이 휴식, 종소리, 마지막 3초 알림까지. 집에서 혼자 연습할 때 무료로 써요.'
timer = re.sub(r'<meta name="description" content="[^"]*">', lambda _: '<meta name="description" content="' + description + '">', timer, count=1)
share = ('<link rel="canonical" href="https://ownpacelab.com/timer">'
         '<meta property="og:type" content="website"><meta property="og:url" content="https://ownpacelab.com/timer">'
         '<meta property="og:title" content="라운드 타이머 | 오운랩"><meta property="og:description" content="' + description + '">')
share += '<meta property="og:image" content="https://ownpacelab.com/og-timer.png"><meta property="og:image:alt" content="오운랩의 초록색 라운드 시계">'
shutil.copyfile(source / "og-timer.png", root / "og-timer.png")
timer = timer.replace('</head>', share + '\n</head>', 1)
(root / 'timer.html').write_text(timer)

# Old addresses (/preview/first-letter/..., /preview/kakao/) move to the new ones, query and hash kept.
def stub(path, target):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="robots" content="noindex">'
        '<title>오운랩</title><script>{const u=new URL(' + repr(target) + ',location.href);'
        'u.search=location.search;u.hash=location.hash;location.replace(u.href)}</script></head>'
        '<body><a href="' + target + '">오운랩으로 이동</a></body></html>')
old_dir = root / 'preview' / 'first-letter'
stub(old_dir / 'index.html', '../../letter.html')
for name in ('home', 'classes', 'letters', 'account', 'manage', 'create', 'attendance'):
    stub(old_dir / (name + '.html'), '../../' + name + '.html')
stub(old_dir / 'pilot.html', '../../my-classes')
stub(root / 'pilot.html', './my-classes')
stub(root / 'preview' / 'kakao' / 'index.html', '../../kakao/')
