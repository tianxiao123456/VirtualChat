"""Offline fixtures only. No user preferences, network, keys or audio."""
from pathlib import Path
import subprocess, tempfile
root=Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as tmp:
    src=root/"Sources"
    # These bindings never send a network request; check the UI uses the
    # confirmed account and no manual/unknown preference leaks into auto mode.
    page=(src/"VoiceCallView.swift").read_text().replace(" ","")
    assert 'source.legacyManual)&&source.explicitLow)' in page
    assert 'reasoningEffort:low?"low":nil' in page
    assert 'modelPins=updated;selection=choice.route' in page
    assert 'onDismiss:finishModelSheet' in page
    assert 'source(for:choice.route)' in page

    subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",*[str(src/f) for f in ("APICredentialFiles.swift","ChatAPI.swift","CallStreamingAPI.swift","CallModelPolicy.swift")],str(Path(__file__).with_name("Smoke.swift")),"-o",tmp+"/test"],check=True)
    subprocess.run([tmp+"/test"],check=True)
