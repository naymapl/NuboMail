#!/usr/bin/env python3
"""A small IMAP and SMTP server on this Mac, for the engine's tests. Everything is in memory.

Prints its two ports, then obeys lines on standard input:
  deliver <folder> <path>   adds the message in a file
  seen <folder> <uid>       marks a message read, as another mail program would
  remove <folder> <uid>     deletes one
  dump                      prints the state as one line of JSON
  drop                      SMTP closes the connection after the next message instead of confirming it
"""
import base64, json, re, socketserver, sys, threading, time

PASSWORD = 'pass "word"\\'
lock = threading.RLock()
drop_next = False
sent = []
idlers = {}


class Folder:
    def __init__(self, attributes=""):
        self.attributes, self.next, self.messages = attributes, 1, []

    def add(self, raw, flags=()):
        self.messages.append({"uid": self.next, "raw": raw, "flags": set(flags), "date": time.strftime("%d-%b-%Y %H:%M:%S +0000", time.gmtime())})
        self.next += 1


folders = {"INBOX": Folder(), "[Gmail]": Folder("\\Noselect"), "[Gmail]/Wys&AUI-ane": Folder("\\Sent"), "[Gmail]/Kosz": Folder("\\Trash"),
           "Drafts": Folder("\\Drafts"), "Archiwum": Folder(), 'Dziwny "folder"': Folder()}


def notify(name):
    for handler in list(idlers.get(name, ())):
        try:
            handler.send(f"* {len(folders[name].messages)} EXISTS")
        except OSError:
            pass


class IMAP(socketserver.StreamRequestHandler):
    def send(self, line):
        self.wfile.write((line if isinstance(line, bytes) else line.encode()) + b"\r\n")
        self.wfile.flush()

    def command(self):
        """The next command with its literals put in as quoted placeholders."""
        text, literals = b"", []
        while True:
            line = self.rfile.readline()
            if not line:
                return None, []
            text += line.rstrip(b"\r\n")
            found = re.search(rb"\{(\d+)\}$", text)
            if not found:
                return text.decode("utf-8", "replace"), literals
            self.send("+ go on")
            literals.append(self.rfile.read(int(found[1])))
            text = text[:found.start()] + b"\0"

    @staticmethod
    def words(text):
        out = []
        for quoted, group, atom in re.findall(r'"((?:[^"\\]|\\.)*)"|(\([^)]*\))|((?:[^\s"\[]|\[[^\]]*\])+)', text):
            out.append(group or atom or re.sub(r"\\(.)", r"\1", quoted))
        return out

    def handle(self):
        self.folder = None
        self.send("* OK [CAPABILITY IMAP4rev1] ready")
        while True:
            text, literals = self.command()
            if text is None:
                return
            tag, _, rest = text.partition(" ")
            words = self.words(rest)
            name = words[0].upper()
            uid = name == "UID"
            if uid:
                words = words[1:]
                name = words[0].upper()
            try:
                with lock:
                    answer = getattr(self, "do_" + name.lower())(words[1:], literals, uid, tag, rest)
            except KeyError as error:
                answer = f"NO no such folder {error}"
            if name == "IDLE":
                continue
            self.send(f"{tag} {answer or 'OK done'}")
            if name == "LOGOUT":
                return

    def do_capability(self, *_):
        self.send("* CAPABILITY IMAP4rev1 IDLE MOVE UIDPLUS")

    def do_login(self, words, *_):
        if words[1] == "busy":
            return "NO [UNAVAILABLE] Too many connections"
        if words != ["jan@example.com", PASSWORD]:
            return "NO [AUTHENTICATIONFAILED] Invalid credentials"

    def do_authenticate(self, words, *_):
        self.send("+ ")
        answer = base64.b64decode(self.rfile.readline())
        if words[0] == "XOAUTH2":
            if answer == b"user=jan@example.com\1auth=Bearer good\1\1":
                return
            self.send("+ " + base64.b64encode(b'{"status":"400"}').decode())
            self.rfile.readline()
        return "NO AUTHENTICATE failed"

    def do_logout(self, *_):
        self.send("* BYE see you")

    def do_list(self, words, *_):
        if words[1] == "":
            self.send('* LIST (\\Noselect) "/" ""')
            return
        for name, folder in folders.items():
            escaped = name.replace("\\", "\\\\").replace('"', '\\"')
            if '"' in name:  # Some servers send awkward names as literals.
                self.send(f'* LIST ({folder.attributes}) "/" {{{len(name)}}}\r\n{name}')
            else:
                self.send(f'* LIST ({folder.attributes}) "/" "{escaped}"')

    def do_status(self, words, *_):
        folder = folders[words[0]]
        unseen = sum("\\Seen" not in m["flags"] for m in folder.messages)
        self.send(f'* STATUS "x" (MESSAGES {len(folder.messages)} UNSEEN {unseen})')

    def do_select(self, words, *_):
        self.folder = words[0]
        self.send("* FLAGS (\\Seen \\Flagged)")
        self.send(f"* {len(folders[words[0]].messages)} EXISTS")

    def pick(self, numbers, uid):
        messages, picked = folders[self.folder].messages, []
        for part in numbers.split(","):
            low, _, high = part.partition(":")
            low, high = int(low), int(high or low)
            picked += [(i + 1, m) for i, m in enumerate(messages) if low <= (m["uid"] if uid else i + 1) <= high]
        return picked

    def do_fetch(self, words, literals, uid, tag, rest):
        # Inside the parentheses, brackets keep their content.
        for number, m in self.pick(words[0], uid):
            line = f"* {number} FETCH (UID {m['uid']}".encode()
            if "FLAGS" in rest:
                line += f" FLAGS ({' '.join(sorted(m['flags']))})".encode()
            if "INTERNALDATE" in rest:
                line += f' INTERNALDATE "{m["date"]}"'.encode()
            if "RFC822.SIZE" in rest:
                line += f" RFC822.SIZE {len(m['raw'])}".encode()
            part = re.search(r"BODY\.PEEK\[\](<0\.(\d+)>)?", rest)
            if part:
                body = m["raw"][:int(part[2])] if part[1] else m["raw"]
                line += f" BODY[]{'<0>' if part[1] else ''} {{{len(body)}}}\r\n".encode() + body
            self.send(line + b")")
        self.send("* OK still here")

    def do_search(self, words, literals, *_):
        messages = folders[self.folder].messages
        if words[0] == "UNSEEN":
            found = [m for m in messages if "\\Seen" not in m["flags"]]
        else:
            wanted = (literals[0] if literals else words[-1].encode()).lower()
            found = [m for m in messages if wanted in m["raw"].lower()]
        self.send("* SEARCH " + " ".join(str(m["uid"]) for m in found))

    def do_store(self, words, literals, uid, tag, rest):
        flags = set(re.search(r"\(([^)]*)\)", rest)[1].split())
        for _, m in self.pick(words[0], uid):
            m["flags"] = m["flags"] | flags if words[1].startswith("+") else m["flags"] - flags

    def do_move(self, words, literals, uid, *_):
        target = folders[words[1]]
        for _, m in self.pick(words[0], uid):
            target.add(m["raw"], m["flags"])
            folders[self.folder].messages.remove(m)
            self.send("* 1 EXPUNGE")

    def do_expunge(self, words, literals, uid, *_):
        chosen = [m for _, m in self.pick(words[0], uid)] if words else folders[self.folder].messages
        folders[self.folder].messages = [m for m in folders[self.folder].messages if m not in chosen or "\\Deleted" not in m["flags"]]

    def do_append(self, words, literals, *_):
        folders[words[0]].add(literals[0], words[1].strip("()").split())

    def do_create(self, words, *_):
        if words[0] in folders:
            return "NO [ALREADYEXISTS] exists"
        folders[words[0]] = Folder()

    def do_rename(self, words, *_):
        folders[words[1]] = folders.pop(words[0])

    def do_delete(self, words, *_):
        folders.pop(words[0])

    def do_subscribe(self, *_): pass
    do_unsubscribe = do_subscribe

    def do_idle(self, words, literals, uid, tag, rest):
        self.send("+ idling")
        idlers.setdefault(self.folder, []).append(self)
        lock.release()
        try:
            self.rfile.readline()
        finally:
            lock.acquire()
            idlers[self.folder].remove(self)
        self.send(f"{tag} OK idle done")


class SMTP(socketserver.StreamRequestHandler):
    def send(self, line):
        self.wfile.write(line.encode() + b"\r\n")

    def handle(self):
        global drop_next
        self.send("220 ready")
        envelope = {"to": []}
        while True:
            line = self.rfile.readline().decode().strip()
            word = line.upper()
            if word.startswith("EHLO"):
                self.send("250-hello\r\n250-SIZE 1000000\r\n250 AUTH PLAIN LOGIN XOAUTH2")
            elif word.startswith("AUTH PLAIN"):
                good = base64.b64decode(line.split()[2]) == f"\0jan@example.com\0{PASSWORD}".encode()
                self.send("235 welcome" if good else "535 5.7.8 bad credentials")
            elif word.startswith("AUTH XOAUTH2"):
                if b"Bearer good" in base64.b64decode(line.split()[2]):
                    self.send("235 welcome")
                else:
                    self.send("334 e30=")
                    self.rfile.readline()
                    self.send("535 expired")
            elif word.startswith("MAIL FROM"):
                envelope = {"from": line[10:], "to": []}
                self.send("250 ok")
            elif word.startswith("RCPT TO"):
                if "refused@" in line:
                    self.send("550 no such person")
                else:
                    envelope["to"].append(line[8:])
                    self.send("250 ok")
            elif word == "DATA":
                self.send("354 go on")
                data = b""
                while True:
                    line = self.rfile.readline()
                    if line == b".\r\n":
                        break
                    data += line[1:] if line.startswith(b".") else line
                with lock:
                    if drop_next:
                        drop_next = False
                        return
                    sent.append(dict(envelope, raw=data.decode("ascii")))
                self.send("250 queued")
            else:
                self.send("221 bye")
                return


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, *_): pass


servers = [Server(("127.0.0.1", 0), handler) for handler in (IMAP, SMTP)]
for server in servers:
    threading.Thread(target=server.serve_forever, daemon=True).start()
print(*(s.server_address[1] for s in servers), flush=True)

for line in sys.stdin:
    words = line.rstrip("\n").split("\t")
    with lock:
        if words[0] == "deliver":
            folders[words[1]].add(open(words[2], "rb").read())
            notify(words[1])
        elif words[0] == "seen":
            next(m for m in folders[words[1]].messages if m["uid"] == int(words[2]))["flags"].add("\\Seen")
        elif words[0] == "remove":
            folders[words[1]].messages = [m for m in folders[words[1]].messages if m["uid"] != int(words[2])]
        elif words[0] == "drop":
            drop_next = True
        elif words[0] == "dump":
            pass
        print(json.dumps({"folders": {n: [{"uid": m["uid"], "flags": sorted(m["flags"]), "raw": m["raw"].decode("latin-1")} for m in f.messages]
                                      for n, f in folders.items()}, "sent": sent}), flush=True)
