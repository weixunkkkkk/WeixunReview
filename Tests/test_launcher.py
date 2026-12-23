"""Exercise the production launcher with an isolated home directory and a substitute for Launch Services."""
from pathlib import Path
import os
import shlex
import subprocess
import tempfile
import unittest

LAUNCHER = Path(__file__).resolve().parents[1] / 'Scripts' / 'open_review.sh'

class LauncherSuite(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name)
        self.log = self.home / 'opens'
        self.stub = self.home / 'open'
        self.stub.write_text('''#!/bin/bash
printf '%s\\n' "$@" >> "$HOME/opens"
if [[ "$2" == "$HOME/Applications/微醺审片台.app" && "$APP_FAIL" == "yes" ]]; then exit 1; fi
if [[ "$2" == "Google Chrome" && "$CHROME_FAIL" == "yes" ]]; then exit 1; fi
exit 0
''')
        self.stub.chmod(0o700)
        self.launcher = self.home / "run.sh"
        self.launcher.write_text(LAUNCHER.read_text().replace('/usr/bin/open', shlex.quote(str(self.stub))))
        self.video = self.home / "Demo 剪辑（第二版）.mp4"
        self.srt = self.video.with_suffix('.srt')
        self.web = self.home / 'Documents/demo/backup.html'
        self.app = self.home / "Applications/微醺审片台.app"
        self.binary = self.app / "Contents/MacOS/WeixunReview"
        for file in (self.video, self.srt, self.web, self.binary):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("stub")
        self.binary.chmod(0o700)

    def invoke(self, *args, expect=0, **extra):
        env = dict(os.environ)
        env.update(HOME=str(self.home), WEIXUN_REVIEW_APP="", WEIXUN_REVIEW_HTML=str(self.web))
        env.update(extra)
        p = subprocess.run(['/bin/bash',self.launcher,*args], env=env, capture_output=True, text=True)
        self.assertEqual(p.returncode,expect,p.stderr)
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_normal(self):
        self.assertEqual(self.invoke(self.video,self.srt),['-a',str(self.app),str(self.video),str(self.srt)])
    def test_without_srt(self):
        self.assertEqual(self.invoke(self.video),['-a',str(self.app),str(self.video)])
    def test_compatibility_files(self):
        for ext in ('mkv','WebM','avi','MXF'):
            self.log.write_text("")
            movie=self.video.with_suffix('.'+ext)
            movie.write_text("stub")
            self.assertEqual(self.invoke(movie,self.srt),['-a',str(self.app),str(movie),str(self.srt)])
    def test_custom_location(self):
        custom = self.home / "other" / self.app.name
        custom.parent.mkdir()
        self.app.rename(custom)
        self.assertEqual(self.invoke(self.video,WEIXUN_REVIEW_APP=str(custom)),['-a',str(custom),str(self.video)])
    def test_no_browser_by_default(self):
        self.binary.chmod(0o600)
        self.assertEqual(self.invoke(self.video,WEIXUN_REVIEW_HTML="",expect=69),[])
    def test_missing_app(self):
        self.binary.chmod(0o600)
        self.assertEqual(self.invoke(self.video),['-a','Google Chrome',str(self.web)])
    def test_failed_launch(self):
        self.assertEqual(self.invoke(self.video,APP_FAIL='yes',CHROME_FAIL='yes')[-3:],['-a','Microsoft Edge',str(self.web)])
    def test_missing_source(self):
        self.assertEqual(self.invoke(self.home/'missing.mp4',expect=64),[])
        self.assertEqual(self.invoke(self.video,self.home/'missing.srt',expect=66),[])
    def test_avoid_wrong_document_type(self):
        self.assertEqual(self.invoke(self.video,self.video,expect=64),[])
        self.assertEqual(self.invoke(self.web,expect=64),[])
if __name__ == '__main__':
    unittest.main()
