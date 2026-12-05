"""Build and load matching phone and service packages from reviewed alignment."""

import argparse
import hashlib
import json
import logging
import os
import re
import shutil
import subprocess
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

if os.name == "nt":
    import msvcrt
else:
    import fcntl

import numpy as np

from service.help_contract import ContentPackage, Passage
from service.retrieval import SearchIndex

MODEL_NAME = "BAAI/bge-small-en-v1.5"
DIMENSIONS = 384
QUERY_PREFIX = "Represent this sentence for searching relevant passages: "
KEY = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,99}\Z")
AUDIO_SUFFIXES = {".mp3", ".m4a", ".wav"}
LOG = logging.getLogger("loreflow.content")


def json_bytes(value) -> bytes:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def read_json(path: Path):
    return json.loads(path.read_bytes())


def write_json(path: Path, value):
    path.write_bytes(json_bytes(value))


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_digest(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def require(condition, message: str):
    if not condition:
        raise ValueError(message)


def key(value):
    require(isinstance(value, str) and KEY.fullmatch(value), "Invalid package or row identifier")
    return value


def within(root: Path, path: str) -> Path:
    resolved = (root / path).resolve()
    require(resolved.is_relative_to(root.resolve()), "Package path escapes its root")
    return resolved


class Encoder:
    def __init__(self, revision: str, *, local_files_only: bool):
        from sentence_transformers import SentenceTransformer

        require(bool(re.fullmatch(r"[0-9a-f]{40}", revision)), "Use an exact encoder commit")
        self.model = SentenceTransformer(
            MODEL_NAME, revision=revision, local_files_only=local_files_only,
        )

    def passages(self, text: list[str]) -> np.ndarray:
        return self.model.encode(text, normalize_embeddings=True, show_progress_bar=False)

    def query(self, text: str) -> np.ndarray:
        return self.model.encode(
            QUERY_PREFIX + text, normalize_embeddings=True, show_progress_bar=False,
        )


def measure_audio(audio: Path) -> int:
    """Decode the complete recording and read its stream duration in milliseconds."""
    subprocess.run(
        ["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(audio),
         "-map", "0:a:0", "-f", "null", "-"],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )
    duration = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
         "stream=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(audio)],
        text=True,
    )
    return round(float(duration.strip()) * 1000)


def _validate_alignment(chapters, rows, duration):
    require(type(duration) is int and duration > 0, "Invalid recording duration")
    require(bool(chapters) and bool(rows), "Chapters and passages are required")
    starts = {}
    previous_start = -1
    for chapter in chapters:
        identifier, start = key(chapter["chapter_id"]), chapter["start_ms"]
        require(identifier not in starts, "Duplicate chapter ID")
        require(isinstance(chapter["label"], str) and chapter["label"].strip(), "Empty chapter label")
        require(type(start) is int and previous_start < start < duration, "Invalid chapter start")
        starts[identifier] = start
        previous_start = start
    require(next(iter(starts.values())) == 0, "First chapter must start at zero")
    ends = dict(zip(starts, [*list(starts.values())[1:], duration], strict=True))

    ids = set()
    previous_end = 0
    for row in rows:
        identifier, chapter = key(row["passage_id"]), row["chapter_id"]
        start, end = row["start_ms"], row["end_ms"]
        require(identifier not in ids, "Duplicate passage ID")
        require(type(start) is int and type(end) is int, "Passage times must be integer milliseconds")
        require(chapter in starts and starts[chapter] <= start < end <= ends[chapter],
                "Passage outside its chapter")
        require(previous_end <= start, "Passages overlap or are out of order")
        ids.add(identifier)
        previous_end = end


def _validate_vectors(matrix: np.ndarray, rows: int):
    require(matrix.shape == (rows, DIMENSIONS), "Wrong matrix count or dimensions")
    require(matrix.dtype == np.dtype("float32"), "Wrong matrix dtype")
    require(np.isfinite(matrix).all(), "Non-finite search vector")
    require(np.allclose(np.linalg.norm(matrix, axis=1), 1, atol=1e-4, rtol=0),
            "Search vectors must have unit norm")


@dataclass(frozen=True)
class LoadedBook:
    package: ContentPackage
    index: SearchIndex
    title: str = ""


def load_book(root: Path, entry: dict, encoder_revision: str) -> LoadedBook:
    title = entry.get("title", "")
    require(isinstance(title, str), "Invalid catalog title")
    location = within(root, entry["package_location"])
    shared = read_json(location / "service" / "manifest.json")
    manifest_fingerprint = digest(json_bytes(shared))
    require(entry["manifest_fingerprint"] == manifest_fingerprint, "Manifest fingerprint mismatch")
    for field in ("book_id", "package_version", "duration_ms"):
        require(entry[field] == shared[field], f"Manifest {field} mismatch")

    rows = shared["passages"]
    _validate_alignment(shared["chapters"], rows, shared["duration_ms"])
    texts = read_json(location / "service" / "transcript.json")
    ids = [row["passage_id"] for row in rows]
    require(set(texts) == set(ids) and all(isinstance(text, str) and text.strip() for text in texts.values()),
            "Transcript ID or text mismatch")
    require(digest(json_bytes(texts)) == shared["transcript_hash"], "Transcript hash mismatch")
    expected = {
        "book_id": shared["book_id"], "package_version": shared["package_version"],
        "transcript_hash": shared["transcript_hash"], "manifest_fingerprint": manifest_fingerprint,
        "encoder": MODEL_NAME, "encoder_revision": encoder_revision, "dimensions": DIMENSIONS,
        "passage_ids": ids,
    }
    search = read_json(location / "service" / "search.json")
    matrix_hash = search.pop("matrix_hash", None)
    require(search == expected, "Search metadata mismatch")

    matrix_file = location / "service" / "vectors.npy"
    vectors = np.load(matrix_file, allow_pickle=False)
    _validate_vectors(vectors, len(ids))
    require(file_digest(matrix_file) == matrix_hash, "Search matrix hash mismatch")
    passages = tuple(Passage(**row, text=texts[row["passage_id"]]) for row in rows)
    package = ContentPackage(manifest_fingerprint, shared["duration_ms"], passages)
    return LoadedBook(package, SearchIndex.from_passages(passages, vectors), title=title)


def load_library(root: Path, encoder_revision: str) -> dict[tuple[str, str], LoadedBook]:
    entries = read_json(root / "catalog.json")
    library = {}
    seen = set()
    for entry in entries:
        identity = (key(entry["book_id"]), key(entry["package_version"]))
        require(identity not in seen, "Duplicate library package")
        seen.add(identity)
        try:
            library[identity] = load_book(root, entry, encoder_revision)
        except FileNotFoundError:
            LOG.warning("Missing service package book_id=%s package_version=%s", *identity)
    return library


def _prepare_book(
    descriptor: Path, staged: Path, output: Path, revision: str,
    encode: Callable[[list[str]], np.ndarray], probe: Callable[[Path], int],
):
    source = read_json(descriptor)
    book, version = key(source["book_id"]), key(source["package_version"])
    catalog = {field: source[field] for field in ("title", "author", "narrator", "language")}
    attribution = source["attribution"]
    for field, value in (catalog | {"attribution": attribution}).items():
        require(isinstance(value, str) and value.strip(), f"Missing {field}")
    require(catalog["language"] == "en", "Only English titles are supported")

    audio = descriptor.parent / source["audio"]
    require(audio.suffix.lower() in AUDIO_SUFFIXES, "Unsupported recording format")
    audio_hash = file_digest(audio)
    measured = probe(audio)
    chapters = source["chapters"]
    rows = [{field: row[field] for field in ("passage_id", "chapter_id", "start_ms", "end_ms")}
            for row in source["passages"]]
    _validate_alignment(chapters, rows, measured)
    transcript = {row["passage_id"]: row["text"] for row in source["passages"]}
    require(all(isinstance(text, str) and text.strip() for text in transcript.values()),
            "Empty or invalid transcript text")

    manifest = {
        "book_id": book, "package_version": version, "duration_ms": measured,
        "chapters": chapters, "passages": rows, "audio_hash": audio_hash,
        "transcript_hash": digest(json_bytes(transcript)),
    }
    fingerprint = digest(json_bytes(manifest))
    build_id = f"{fingerprint}-{key(revision)}"
    relative = Path("books", book, version, build_id)
    for previous in (output / relative.parent).iterdir() if (output / relative.parent).exists() else ():
        require(previous.name.startswith(f"{fingerprint}-"), "Changed content requires a new version")

    target = staged / relative
    (target / "phone").mkdir(parents=True)
    (target / "service").mkdir()
    asset_name = f"audio{audio.suffix.lower()}"
    staged_audio = target / "phone" / asset_name
    shutil.copyfile(audio, staged_audio)
    require(file_digest(staged_audio) == manifest["audio_hash"], "Recording changed during build")
    write_json(target / "phone" / "manifest.json", manifest)
    write_json(target / "service" / "manifest.json", manifest)
    write_json(target / "service" / "transcript.json", transcript)
    vectors = encode(list(transcript.values()))
    _validate_vectors(vectors, len(rows))
    matrix_file = target / "service" / "vectors.npy"
    np.save(matrix_file, vectors, allow_pickle=False)
    write_json(target / "service" / "search.json", {
        "book_id": book, "package_version": version, "manifest_fingerprint": fingerprint,
        "transcript_hash": manifest["transcript_hash"], "passage_ids": list(transcript),
        "encoder": MODEL_NAME, "encoder_revision": revision, "dimensions": DIMENSIONS,
        "matrix_hash": file_digest(matrix_file),
    })
    entry = catalog | {
        "book_id": book, "package_version": version, "manifest_fingerprint": fingerprint,
        "duration_ms": measured, "package_location": relative.as_posix(), "audio": asset_name,
        "attribution": attribution,
    }
    load_book(staged, entry, revision)
    return entry


@contextmanager
def _exclusive_lock(path: Path):
    """Acquire an advisory exclusive lock on a build lock file."""
    with path.open("a+") as lock:
        if os.name == "nt":
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
            try:
                yield
            finally:
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
        else:
            fcntl.flock(lock, fcntl.LOCK_EX)
            yield


def build_library(descriptors, output: Path, revision: str, encode, probe=measure_audio):
    """Publish the catalog last, after both targets for every book are validated."""
    output.mkdir(parents=True, exist_ok=True)
    with _exclusive_lock(output / ".build.lock"):
        _build_locked(descriptors, output, revision, encode, probe)


def _build_locked(descriptors, output, revision, encode, probe):
    with tempfile.TemporaryDirectory(prefix=".build-", dir=output) as staging:
        staged = Path(staging)
        entries = []
        seen = set()
        for descriptor in descriptors:
            entry = _prepare_book(descriptor, staged, output, revision, encode, probe)
            book = entry["book_id"]
            require(book not in seen, "Catalog must contain only one edition of each book")
            seen.add(book)
            entries.append(entry)

        require(entries, "The catalog must contain at least one book")
        write_json(staged / "catalog.json", entries)
        for entry in entries:
            relative = entry["package_location"]
            target = output / relative
            if target.exists():
                load_book(output, entry, revision)
                require(file_digest(target / "phone" / entry["audio"]) ==
                        read_json(target / "phone" / "manifest.json")["audio_hash"],
                        "Existing phone recording is corrupt")
                require((target / "phone" / "manifest.json").read_bytes() ==
                        (target / "service" / "manifest.json").read_bytes(),
                        "Existing phone manifest is corrupt")
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                (staged / relative).rename(target)
        (staged / "catalog.json").replace(output / "catalog.json")


def export_phone(root: Path, destination: Path):
    entries = read_json(root / "catalog.json")
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".export-", dir=destination) as staging:
        staged = Path(staging)
        # Flatten package directories. Flutter declares a directory's immediate files as assets.
        phone_entries = []
        for entry in entries:
            relative = Path(entry["package_location"])
            package = within(root, str(relative / "phone"))
            manifest_name = f"{entry['book_id']}-{entry['manifest_fingerprint']}.json"
            audio_name = f"{entry['book_id']}-{entry['manifest_fingerprint']}{Path(entry['audio']).suffix}"
            payload = (package / "manifest.json").read_bytes()
            manifest = json.loads(payload)
            require(digest(json_bytes(manifest)) == entry["manifest_fingerprint"],
                    "Phone manifest fingerprint mismatch")
            require(file_digest(package / entry["audio"]) == manifest["audio_hash"],
                    "Phone audio hash mismatch")
            (staged / manifest_name).write_bytes(payload)
            shutil.copyfile(package / entry["audio"], staged / audio_name)
            phone_entries.append(entry | {"package_location": manifest_name, "audio": audio_name})

        write_json(staged / "catalog.json", phone_entries)
        for file in staged.iterdir():
            if file.name != "catalog.json":
                file.replace(destination / file.name)
        (staged / "catalog.json").replace(destination / "catalog.json")
        active = {name for entry in phone_entries for name in (entry["package_location"], entry["audio"])}
        for file in destination.iterdir():
            if file.is_file() and file.name not in active | {"catalog.json"}:
                if re.fullmatch(r"[a-zA-Z0-9._-]+-[0-9a-f]{64}\.(json|wav|mp3|m4a)", file.name):
                    file.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("build")
    build.add_argument("descriptors", nargs="+", type=Path)
    build.add_argument("--output", type=Path, required=True)
    build.add_argument("--encoder-revision", required=True)
    build.add_argument("--local-files-only", action="store_true")
    export = commands.add_parser("export-phone")
    export.add_argument("root", type=Path)
    export.add_argument("destination", type=Path)
    args = parser.parse_args()
    if args.command == "build":
        encoder = Encoder(args.encoder_revision, local_files_only=args.local_files_only)
        build_library(args.descriptors, args.output, args.encoder_revision, encoder.passages)
    else:
        export_phone(args.root, args.destination)


if __name__ == "__main__":
    main()
