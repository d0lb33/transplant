"""dxone.py <shader.dxbc> <out base> [<geometry shader.dxbc>]: rewrite one Direct3D 11 shader to Metal.
Writes <out base>.metal (the Metal source, when the shader has code of its own) and <out base>.json (how its
resources are bound). With a geometry or hull shader given, the vertex shader is rewritten in the form that shader needs.
Run by a converted app's shader helper the first time the program creates a shader."""
import sys; sys.dont_write_bytecode = True
import os, json
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'pe2mac'))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dxbc

def put(path, text):   # whole file or nothing: the app may be reading the folder
    with open(path + '.tmp', 'w') as f: f.write(text)
    os.replace(path + '.tmp', path)

def one(src, base, gs=None):
    """rewrite one shader; returns None when done, else the reason it was not"""
    name = os.path.basename(base); b = open(src, 'rb').read()
    try:
        if gs:
            g = dxbc.Shader(open(gs, 'rb').read())
            if g.kind == 'hs': text, bind = dxbc.rewrite(b, name, tess=True)
            else:
                r = dxbc.slice_gs(g)
                if not r: return 'geometry shader form not handled'
                text, bind = dxbc.rewrite(b, name, layer=(r[1], r[2]))
        else:
            text, bind = dxbc.rewrite(b, name)
        put(base + '.metal', text); put(base + '.json', json.dumps(bind))
    except dxbc.Bad as e:
        if str(e) == 'geometry shader' and not gs and dxbc.slice_gs(dxbc.Shader(b)):
            put(base + '.json', json.dumps({'pass': 1}))
        else:
            return f'{name}: {e}'
    except Exception as e:   # a shader this tool cannot read must not end the helper the program keeps running
        return f'{name}: {type(e).__name__}: {e}'
    return None

if sys.argv[1:] == ['--serve']:
    # the program starts this once and sends one request per line, "<shader>\t<out base>[\t<geometry shader>]";
    # each answer is one line, "ok" or "fail <reason>". Saves an interpreter start for every new shader.
    for line in sys.stdin:
        f = line.rstrip('\n').split('\t')
        why = one(*f[:3]) if len(f) >= 2 else 'bad request'
        sys.stdout.write('ok\n' if why is None else 'fail ' + why.replace('\n', ' ') + '\n'); sys.stdout.flush()
else:
    why = one(*sys.argv[1:4])
    if why: sys.exit(why)
