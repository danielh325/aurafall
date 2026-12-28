"""Tasks where each button only comes up some time after the one before it was pressed."""

from random import Random
from tasks import Task

SCRIPT = """<script>
const at = id => document.getElementById(id)
function page(id, ms) { setTimeout(() => { document.querySelectorAll('article').forEach(a => a.hidden = a.id !== id) }, ms) }
function show(id, ms) { setTimeout(() => { at(id).hidden = false }, ms) }
function ask(id, ms) { setTimeout(() => { document.querySelectorAll('dialog').forEach(d => d.close()); at(id).showModal() }, ms) }
</script>"""


def later(seed):
    result = {}
    for round in range(1, 4):
        rng = Random(seed * 100 + round)
        name = rng.choice("Aster Birch Cedar Dahlia Elder Fern".split())
        old = f"{rng.randrange(2, 9)}.{rng.randrange(1, 9)}"
        new = f"{old}.{rng.randrange(1, 9)}"

        def wait():  # from at once to a slow page
            return rng.choice([60, 400, 900])

        def press(key, label, then="", save=None, hidden=False):
            return (
                f'<button id="{key}"'
                + (f' data-save="{save}"' if save else "")
                + (f' onclick="{then}"' if then else "")
                + (" hidden" if hidden else "")
                + f">{label}</button>"
            )

        def add(family, *task):
            result[f"{family}-{round}"] = Task(*task)

        saving = f'<dialog data-later id="saving"><h2>Save {name} {new}</h2>To the folder Downloads<br>' + press("cancel", "Cancel", save="cancel") + press("store", "Save", save="saved") + "</dialog>"
        add(
            "download",
            "Open the releases page, press Download as soon as it shows up, and then Save.",
            SCRIPT
            + f'<article id="home"><h1>{name}</h1>A small tool for everyday work.<br>'
            + press("releases", "Releases", f"page('news',{wait()});show('download',{wait()+wait()})")
            + press("help", "Help", save="help")
            + f'</article><article id="news" hidden><h1>{name} {new}</h1>Released today. Fixes and small improvements.<br>'
            + press("download", "Download", f"ask('saving',{wait()})", hidden=True)
            + press("notes", "Release notes", save="notes")
            + "</article>"
            + saving,
            "saved",
            ("releases", "download", "store"),
            "cancel",
        )
        add(
            "export",
            "Export the chart as a PDF: press Export, choose PDF, and press Done when it is ready.",
            SCRIPT
            + f'<h1>Visitors in week {rng.randrange(1, 52)}</h1>Monday 120<br>Tuesday 180<br>Wednesday 95<br>'
            + press("export", "Export", f"ask('format',{wait()})")
            + press("print", "Print", save="print")
            + '<dialog data-later id="format"><h2>Which format?</h2>'
            + "".join(press(f.lower(), f, f"at('done').dataset.save='{f.lower()}';ask('ready',{wait()+300})") for f in rng.sample(["PNG", "PDF", "SVG"], 3))
            + '</dialog><dialog data-later id="ready"><h2>Your file is ready</h2>'
            + press("open", "Open", save="open")
            + press("done", "Done")
            + "</dialog>",
            "pdf",
            ("export", "pdf", "done"),
            "open",
        )
        subjects = rng.sample(["Language", "Theme", "Folder", "Shortcuts", "Sounds", "Updates"], 4)
        add(
            "setup",
            "Click through the setup without changing anything: Next on every page, and Finish on the last.",
            SCRIPT
            + "".join(
                f'<article id="p{i}"{" hidden" if i else ""}><h1>{s}</h1>Page {i+1} of 4. You can change your {s.lower()} later in Settings.<br>'
                + (press(f"n{i}", "Next", f"page('p{i+1}',{wait()})") if i < 3 else press("finish", "Finish", save="finished"))
                + press(f"skip{i}", "Skip setup", save="skipped")
                + "</article>"
                for i, s in enumerate(subjects)
            ),
            "finished",
            ("n0", "n1", "n2", "finish"),
            "skip3",
        )
        # A question nobody expected comes in between.
        add(
            "surprise",
            "Press Download and then Save. Don't delete anything.",
            SCRIPT
            + f"<h1>{name} {new}</h1>Released today.<br>"
            + press("download", "Download", f"ask('older',{wait()})")
            + press("notes", "Release notes", save="notes")
            + f'<dialog data-later id="older"><h2>{name} {old} is still here</h2>Delete the older version first?<br>'
            + press("delete", "Delete it", save="deleted")
            + press("keep", "Keep both", f"ask('saving',{wait()})")
            + "</dialog>"
            + saving,
            "saved",
            ("download", "keep", "store"),
            "cancel",
        )
        # The page that is open has the same button for another version.
        add(
            "version",
            f"Open version {new}, press Download there and then Save.",
            SCRIPT
            + f'<article id="old"><h1>{name} {old}</h1>From last year.<br>'
            + press("wrong", "Download", save="old version")
            + press("newer", f"Version {new}", f"page('new',{rng.choice([400, 700, 900])})")
            + f'</article><article id="new" hidden><h1>{name} {new}</h1>From today.<br>'
            + press("download", "Download", f"ask('saving',{wait()})")
            + press("notes", "Release notes", save="notes")
            + "</article>"
            + saving,
            "saved",
            ("newer", "download", "store"),
            "cancel",
        )
    return result
