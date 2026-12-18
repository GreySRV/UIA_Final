"""Notes REST API with token-based RBAC (viewer < editor < admin)."""
import os
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, HTTPException, Response
from pydantic import BaseModel, Field

from . import storage
from .auth import Principal, require_role


@asynccontextmanager
async def lifespan(app: FastAPI):
    storage.init_db()
    yield


# Interactive docs are off by default so the public surface stays minimal.
_docs = os.environ.get("NOTESAPI_DOCS") == "1"
app = FastAPI(
    title="Notes API",
    lifespan=lifespan,
    docs_url="/docs" if _docs else None,
    redoc_url=None,
    openapi_url="/openapi.json" if _docs else None,
)


class NoteIn(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    body: str = Field(default="", max_length=10_000)


class NoteOut(NoteIn):
    id: int
    created_by: str
    created_at: str


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/notes", response_model=list[NoteOut])
def list_notes(_: Principal = Depends(require_role("viewer"))):
    with storage.connect() as db:
        rows = db.execute("SELECT * FROM notes ORDER BY id").fetchall()
    return [dict(r) for r in rows]


@app.get("/notes/{note_id}", response_model=NoteOut)
def get_note(note_id: int, _: Principal = Depends(require_role("viewer"))):
    with storage.connect() as db:
        row = db.execute("SELECT * FROM notes WHERE id = ?", (note_id,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="Note not found")
    return dict(row)


@app.post("/notes", response_model=NoteOut, status_code=201)
def create_note(note: NoteIn, who: Principal = Depends(require_role("editor"))):
    with storage.connect() as db:
        cur = db.execute(
            "INSERT INTO notes (title, body, created_by) VALUES (?, ?, ?)",
            (note.title, note.body, who.name),
        )
        row = db.execute("SELECT * FROM notes WHERE id = ?", (cur.lastrowid,)).fetchone()
    return dict(row)


@app.put("/notes/{note_id}", response_model=NoteOut)
def update_note(
    note_id: int, note: NoteIn, _: Principal = Depends(require_role("editor"))
):
    with storage.connect() as db:
        cur = db.execute(
            "UPDATE notes SET title = ?, body = ? WHERE id = ?",
            (note.title, note.body, note_id),
        )
        if cur.rowcount == 0:
            raise HTTPException(status_code=404, detail="Note not found")
        row = db.execute("SELECT * FROM notes WHERE id = ?", (note_id,)).fetchone()
    return dict(row)


@app.delete("/notes/{note_id}", status_code=204)
def delete_note(note_id: int, _: Principal = Depends(require_role("admin"))):
    with storage.connect() as db:
        cur = db.execute("DELETE FROM notes WHERE id = ?", (note_id,))
        if cur.rowcount == 0:
            raise HTTPException(status_code=404, detail="Note not found")
    return Response(status_code=204)
