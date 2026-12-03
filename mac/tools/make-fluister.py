"""Makes a whisper.cpp model of Fluister Turbo (Afrikaans and South African English, MIT licence,
digiphyte/fluister-turbo-transformers), without PyTorch.

Fluister is a fine-tune of Whisper large-v3-turbo: the same layout, the same tokenizer and the same
mel filters. So this takes whisper.cpp's own ggml-large-v3-turbo.bin, keeps its header, mel filters
and vocabulary byte for byte, and swaps in Fluister's weights, tensor by tensor, checking every name
and size on the way.

    python make-fluister.py ggml-large-v3-turbo.bin model.safetensors out.bin
"""
import json, struct, sys
import numpy as np

def safetensors(path):
    f = open(path, "rb")
    n = struct.unpack("<Q", f.read(8))[0]
    header = json.loads(f.read(n))
    header.pop("__metadata__", None)
    dt = {"F32": np.float32, "F16": np.float16, "BF16": "bf16"}
    def load(name):
        h = header[name]
        a, b = h["data_offsets"]
        f.seek(8 + n + a)
        raw = f.read(b - a)
        if h["dtype"] == "BF16":
            u = np.frombuffer(raw, dtype=np.uint16).astype(np.uint32) << 16
            arr = u.view(np.float32)
        else:
            arr = np.frombuffer(raw, dtype=dt[h["dtype"]])
        return arr.reshape(h["shape"])
    return header, load

def hf_name(g):
    """whisper.cpp's name for a tensor, in Hugging Face's words (the reverse of convert-h5-to-ggml.py)."""
    fixed = {
        "encoder.ln_post.weight": "encoder.layer_norm.weight", "encoder.ln_post.bias": "encoder.layer_norm.bias",
        "encoder.positional_embedding": "encoder.embed_positions.weight",
        "decoder.ln.weight": "decoder.layer_norm.weight", "decoder.ln.bias": "decoder.layer_norm.bias",
        "decoder.positional_embedding": "decoder.embed_positions.weight",
        "decoder.token_embedding.weight": "decoder.embed_tokens.weight",
    }
    if g in fixed:
        return "model." + fixed[g]
    parts = [("cross_attn_ln", "encoder_attn_layer_norm"), ("cross_attn.query", "encoder_attn.q_proj"), ("cross_attn.key", "encoder_attn.k_proj"),
             ("cross_attn.value", "encoder_attn.v_proj"), ("cross_attn.out", "encoder_attn.out_proj"), ("attn_ln", "self_attn_layer_norm"),
             ("attn.query", "self_attn.q_proj"), ("attn.key", "self_attn.k_proj"), ("attn.value", "self_attn.v_proj"), ("attn.out", "self_attn.out_proj"),
             ("mlp_ln", "final_layer_norm"), ("mlp.0", "fc1"), ("mlp.2", "fc2")]
    h = g.replace(".blocks.", ".layers.")
    for a, b in parts:
        if "." + a + "." in h:
            h = h.replace("." + a + ".", "." + b + ".")
            break
    return "model." + h

def main(base, weights, out):
    header, load = safetensors(weights)
    src = open(base, "rb").read()
    o = open(out, "wb")
    i = 0
    def take(n):
        nonlocal i
        b = src[i:i + n]; i += n; return b
    magic, = struct.unpack("<I", take(4)); assert magic == 0x67676d6c, "not a whisper.cpp model"
    o.write(struct.pack("<I", magic))
    hp = struct.unpack("<11i", take(44)); o.write(struct.pack("<11i", *hp))
    n_mel, n_fft = struct.unpack("<2i", take(8)); o.write(struct.pack("<2i", n_mel, n_fft)); o.write(take(4 * n_mel * n_fft))
    n_vocab, = struct.unpack("<i", take(4)); o.write(struct.pack("<i", n_vocab))
    for _ in range(n_vocab):
        n, = struct.unpack("<i", take(4)); o.write(struct.pack("<i", n)); o.write(take(n))
    used, count = set(), 0
    while i < len(src):
        n_dims, name_len, ttype = struct.unpack("<3i", take(12))
        dims = struct.unpack("<%di" % n_dims, take(4 * n_dims))
        name = take(name_len).decode()
        size = {0: 4, 1: 2}[ttype]
        nel = int(np.prod(dims))
        take(nel * size)  # the base's own data: not used
        hn = hf_name(name)
        if hn not in header:
            raise SystemExit("Fluister has no %s (whisper.cpp %s)" % (hn, name))
        arr = np.ascontiguousarray(load(hn))
        if arr.size != nel:
            raise SystemExit("%s: %d values, whisper.cpp wants %d" % (name, arr.size, nel))
        arr = arr.astype(np.float32 if ttype == 0 else np.float16)
        o.write(struct.pack("<3i", n_dims, name_len, ttype)); o.write(struct.pack("<%di" % n_dims, *dims)); o.write(name.encode())
        o.write(arr.tobytes())
        used.add(hn); count += 1
    o.close()
    left = [k for k in header if k not in used and not k.startswith("proj_out")]
    if left:
        raise SystemExit("Fluister weights not placed: %s" % ", ".join(left[:5]))
    print("done: %d tensors from Fluister, nothing left over" % count)

if __name__ == "__main__":
    main(*sys.argv[1:4])
