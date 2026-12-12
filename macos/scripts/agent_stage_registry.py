"""Persistent, human-readable identities and validated named Stage views."""
import hashlib
import json
import random
import re
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

ANIMALS = ('cobra zebra otter heron fox lynx raven badger wolf tiger panda koala '
           'falcon robin owl deer moose elk bear bison whale dolphin seal orca '
           'turtle gecko iguana frog toad newt finch crane eagle hawk swan goose '
           'duck parrot toucan puffin penguin pelican stork ibis llama alpaca '
           'camel horse pony donkey rabbit hare mouse vole mole beaver squirrel '
           'marten mink ferret weasel wolverine raccoon skunk possum wombat '
           'wallaby kangaroo quokka lemur monkey gorilla gibbon sloth tapir '
           'rhino hippo elephant giraffe gazelle antelope cheetah leopard lion '
           'jaguar puma cougar ocelot caracal serval narwhal walrus manatee '
           'octopus squid lobster crab shrimp manta shark salmon trout carp '
           'koi tuna eel pike perch bass cod herring sardine anchovy jellyfish '
           'starfish seahorse dragonfly butterfly moth beetle cricket mantis '
           'firefly cicada bee wasp ant spider scorpion snail slug mussel '
           'oyster clam scallop corgi terrier husky collie spaniel '
           'aardvark armadillo capybara chinchilla hedgehog porcupine meerkat '
           'mongoose pangolin platypus echidna numbat dingo coyote hyena '
           'fennec okapi kudu oryx impala ibex yak muskox wildebeest '
           'bonobo mandrill tamarin marmoset tarsier loris sifaka '
           'albatross avocet auk bittern budgie bunting canary cardinal '
           'cassowary chickadee cockatoo condor cormorant curlew emu '
           'flamingo goldfinch grebe grouse harrier hoopoe hummingbird '
           'jay kestrel kingfisher kiwi kookaburra lapwing lark loon '
           'magpie nightingale nuthatch ostrich osprey parakeet peacock '
           'pheasant quail quetzal roadrunner sandpiper sparrow spoonbill '
           'starling swift tern thrush vulture waxwing woodpecker wren '
           'axolotl chameleon salamander tortoise crocodile alligator '
           'anaconda python skink cuttlefish nautilus anemone urchin '
           'swordfish marlin sturgeon guppy angelfish clownfish lionfish '
           'pufferfish sunfish barracuda flounder halibut stingray '
           'ladybird lacewing katydid grasshopper damselfly centipede').split()
COLORS = {'Amber':'#e6b75a', 'Coral':'#f19883', 'Teal':'#75cabb',
          'Blue':'#8bb8f3', 'Violet':'#b5a0ec', 'Rose':'#e9a6c4',
          'Mint':'#a3d5a9', 'Lime':'#c1d776', 'Sky':'#91cfe2',
          'Peach':'#eac39b', 'Lilac':'#d1b4df', 'Silver':'#b9c4d1',
          'Scarlet':'#f06458', 'Crimson':'#d95b78', 'Ruby':'#e3799b',
          'Orange':'#f49b4f', 'Gold':'#edc74b', 'Yellow':'#f0e47b',
          'Olive':'#a6ad65', 'Emerald':'#51b98b', 'Jade':'#78bda2',
          'Turquoise':'#50d0ce', 'Cyan':'#68d8ed', 'Cobalt':'#7294e8',
          'Indigo':'#9290df', 'Plum':'#b980bd', 'Magenta':'#e17cce',
          'Copper':'#cd946c', 'Bronze':'#bb9b65', 'Ivory':'#eee5ce',
          'Slate':'#91a3b7', 'Lavender':'#c4b9f0'}


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()[:24]


def group_for(meta, key=None):
    if key:
        return digest('key:' + meta.get('project', '') + ':' + key)
    return digest('source:' + meta.get('source', meta.get('url', meta['id'])) +
                  ':' + meta.get('entry', ''))


def identity(state, key):
    """Called under the Stage state lock; never reassign a retired name."""
    path = state / 'identities.json'
    try:
        registry = json.loads(path.read_text())
    except FileNotFoundError:
        registry = {}
    if key in registry:
        return registry[key]
    used = {v['name'] for v in registry.values()}
    animals = {v['animal'] for v in registry.values()}
    available = [a for a in ANIMALS if a.title() not in animals] or ANIMALS
    choices = [(c, a.title()) for c in COLORS for a in available
               if c + ' ' + a.title() not in used]
    if not choices:
        raise ValueError('Stage identity vocabulary exhausted; existing names are preserved')
    color, animal = random.SystemRandom().choice(choices)
    value = {'name': color + ' ' + animal, 'animal': animal,
             'color': color, 'swatch': COLORS[color]}
    registry[key] = value
    scratch = path.with_suffix('.new')
    scratch.write_text(json.dumps(registry, indent=2) + '\n')
    scratch.replace(path)
    return value


class Sections(HTMLParser):
    def __init__(self):
        super().__init__()
        self.names = []

    def handle_starttag(self, tag, attrs):
        value = dict(attrs).get('data-stage-section', '').strip()
        if value and value not in self.names:
            self.names.append(value)


def discovered_views(root, entry):
    page = root / unquote(urlsplit(entry or '').path)
    if not page.is_file() or page.suffix.lower() not in ('.html', '.htm'):
        return []
    parser = Sections()
    parser.feed(page.read_text(errors='replace'))
    return [{'id': digest(name), 'title': name, 'section': name} for name in parser.names]


def read_manifest(path, root=None, entry=''):
    if path is None or not path.exists():
        return {}, discovered_views(root, entry) if root else []
    try:
        data = json.loads(path.read_text())
        if not isinstance(data, dict):
            raise ValueError('manifest must be an object')
        for field in ('key', 'title'):
            if field in data and (not isinstance(data[field], str) or not data[field].strip()):
                raise ValueError(field + ' must be nonempty text')
        views = data.get('views', [])
        if not isinstance(views, list) or len(views) > 100:
            raise ValueError('views must be a list of at most 100 entries')
        ids = set()
        for view in views:
            if not isinstance(view, dict):
                raise ValueError('each view must be an object')
            if not isinstance(view.get('id'), str) or not re.fullmatch(r'[a-zA-Z0-9_-]{1,80}', view['id']):
                raise ValueError('each view needs a stable id of letters, digits, - or _')
            if view['id'] in ids:
                raise ValueError('duplicate view id: ' + view['id'])
            ids.add(view['id'])
            if not isinstance(view.get('title'), str) or not view['title'].strip():
                raise ValueError('each view needs a title')
            if bool(view.get('path')) == bool(view.get('section')):
                raise ValueError('each view needs either path or section')
            if view.get('section'):
                if not root or not isinstance(view['section'], str):
                    raise ValueError('sections require copied HTML')
                if view['section'] not in [v['section'] for v in discovered_views(root, entry)]:
                    raise ValueError('section does not exist: ' + view['section'])
            else:
                if not isinstance(view['path'], str):
                    raise ValueError('path must be text')
                u = urlsplit(view['path'])
                decoded = unquote(u.path)
                if u.scheme or u.netloc or decoded.startswith('/') or '\\' in decoded or '..' in Path(decoded).parts:
                    raise ValueError('view path must stay within its show')
                if root:
                    target = (root / decoded).resolve()
                    if not target.is_relative_to(root.resolve()) or not target.is_file():
                        raise ValueError('view path does not name a copied file')
        return data, [{k: v[k] for k in ('id', 'title', 'path', 'section') if k in v} for v in views]
    except (ValueError, OSError, TypeError) as error:
        raise SystemExit('agent-show: invalid stage manifest: ' + str(error))


def enrich(meta, state, key=None):
    meta.setdefault('group', group_for(meta, key))
    meta['identity'] = identity(state, 'show:' + meta['group'])
    for view in meta.setdefault('views', []):
        slot = 'id:' + view['id']
        view['identity'] = identity(state, meta['group'] + ':' + slot)
    return meta
