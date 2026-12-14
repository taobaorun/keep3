"""Render the Keep3 device turntables from original geometry in Blender.

Run Blender in background mode with --factory-startup --python render.py --
followed by an output directory and optional shape names. Pass --proof for
one front frame per shape. atlas.py assembles the app resources.
"""
import math
import os
from pathlib import Path
import sys

import bpy
from mathutils import Vector

args = sys.argv[sys.argv.index("--") + 1:]
out = Path(args[0]).absolute()
proof = "--proof" in args
kinds = [a for a in args[1:] if not a.startswith("--")]
if not kinds:
    kinds = ["Stem", "Bud", "Air", "Seal", "Sport", "Band", "Cushion", "QC35II", "Pod", "Mini", "Stereo", "Monitor", "Laptop"]
frames = 144
pi = math.pi
v = Vector

def mat(name, color, rough=.27, metal=0.0, coat=.14):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    n = m.node_tree.nodes.get("Principled BSDF")
    n.inputs["Base Color"].default_value = (*color, 1)
    n.inputs["Roughness"].default_value = rough
    n.inputs["Metallic"].default_value = metal
    n.inputs["Coat Weight"].default_value = coat
    return m

def setup():
    global scene, root, ceramic, ash, graphite, silver, seam, mint, fabric, dark, pearl
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 16 if proof else 12
    scene.cycles.max_bounces = 4
    scene.cycles.use_denoising = False
    scene.render.film_transparent = True
    scene.render.resolution_x = scene.render.resolution_y = 440 if proof else 224
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    scene.render.use_persistent_data = True
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = .22
    scene.world = bpy.data.worlds.new("Lightbox")
    scene.world.color = (.24, .25, .28)
    camera = bpy.data.cameras.new("Ortho")
    cam = bpy.data.objects.new("Camera", camera)
    scene.collection.objects.link(cam)
    cam.location = (0, -9, 1.32)
    cam.rotation_euler = (-v(cam.location)).to_track_quat("-Z", "Y").to_euler()
    camera.type = "ORTHO"
    camera.ortho_scale = 4.5
    scene.camera = cam
    for p, power, size, hue in [
        ((-4,-4,5), 610, 4.1, (1,.96,.90)),
        ((3.8,-3,.8), 215, 3.6, (.80,.90,1)),
        ((2,3.5,4), 720, 3.1, (.93,.98,1)),
        ((-3,2,-2), 270, 2.4, (.85,.92,1)),
        ((0,-2,-3), 53, 2.6, (1,.87,.75))]:
        light = bpy.data.lights.new("Panel", "AREA")
        light.energy = power
        light.shape = "DISK"
        light.size = size
        light.color = hue
        ob = bpy.data.objects.new("Panel", light)
        scene.collection.objects.link(ob)
        ob.location = p
        ob.rotation_euler = (-v(p)).to_track_quat("-Z", "Y").to_euler()
    root = empty("Orbit")
    ceramic = mat("Ivory", (.79,.825,.88), .2, .05, .45)
    ash = mat("Fog", (.40,.44,.52), .44, .09)
    graphite = mat("Graphite", (.028,.035,.052), .35, .4)
    silver = mat("Aluminium", (.55,.59,.68), .28, .83)
    seam = mat("Inlay", (.085,.105,.135), .22, .64)
    mint = mat("Seafoam", (.13,.91,.72), .19, .37)
    fabric = mat("Textile", (.275,.31,.37),.71,0,0)
    dark = mat("Acoustic mesh", (.006,.008,.012), .51, .11, 0)
    pearl = mat("Silicone", (.58,.62,.67), .51)

def empty(name, parent=None, pos=(0,0,0)):
    ob = bpy.data.objects.new(name, None)
    scene.collection.objects.link(ob)
    ob.location = pos
    ob.parent = parent
    return ob

def finish(ob, material, parent, tilt=(0,0,0)):
    ob.parent = parent or root
    ob.data.materials.append(material)
    ob.rotation_euler = tuple(math.radians(x) for x in tilt)
    return ob

def oval(pos, radii, m, p=None, tilt=(0,0,0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=36, ring_count=20, location=pos)
    ob = bpy.context.object
    ob.scale = radii
    for face in ob.data.polygons:
        face.use_smooth = True
    return finish(ob, m, p, tilt)

def stone(pos, radii, m, p=None, tilt=(0,0,0), e=.58):
    # Rounded rectangular superellipsoid with no pinched bevels.
    ob = oval(pos, radii, m, p, tilt)
    for pt in ob.data.vertices:
        pt.co = tuple(math.copysign(abs(x)**e, x) for x in pt.co)
    ob.data.update()
    return ob

def rod(a,b,r,m,p=None,r2=None,bevel=.02):
    a,b=v(a),v(b)
    bpy.ops.mesh.primitive_cone_add(vertices=48, radius1=r, radius2=r if r2 is None else r2,
                                    depth=(b-a).length,location=(a+b)*.5)
    ob = bpy.context.object
    finish(ob,m,p)
    ob.rotation_euler=(b-a).to_track_quat("Z","Y").to_euler()
    mod=ob.modifiers.new("Round", "BEVEL")
    mod.width=bevel
    mod.segments=4
    for face in ob.data.polygons:face.use_smooth=len(face.vertices)<6
    return ob

def tube(points,r,m,p=None):
    curve=bpy.data.curves.new("Spline","CURVE")
    curve.dimensions="3D"
    curve.bevel_depth=r
    curve.bevel_resolution=4
    curve.resolution_u=12
    curve.use_fill_caps=True
    s=curve.splines.new("BEZIER")
    s.bezier_points.add(len(points)-1)
    for ctl,pt in zip(s.bezier_points,points):
        ctl.co=pt
        ctl.handle_left_type=ctl.handle_right_type="AUTO"
    ob=bpy.data.objects.new("Strand",curve)
    scene.collection.objects.link(ob)
    return finish(ob,m,p)

def buds(style):
    seal = style in ("Seal","Sport")
    classic = style=="Stem"
    for side in [-1,1]:
        p=empty("Left" if side<0 else "Right",root,(side*(1.026 if seal else .96),side*.13,.55+side*.14))
        p.rotation_euler=(math.radians(-11),math.radians(-side*(21 if seal else 14)),math.radians(side*27))
        radius=.19 if classic else .222
        end=-2.15 if classic else -1.70 if style=="Sport" else -1.90
        x=side*.30
        rod((x,0,end),(x,0,.15),radius,ceramic,p,radius+.045,.115)
        rod((x,0,end-.014),(x,0,end+.11),radius*.94,silver,p,bevel=.045)
        oval((x,0,end-.017),(.072,.096,.019),dark,p)
        if not classic:
            stone((x,-radius-.007,-1.15),(.089,.021,.32),pearl,p)
            oval((x,-radius-.01,-.79),(.053,.025,.046),graphite,p)
        sx,sy,sz=(.655,.54,.65) if seal else (.71,.55,.69)
        if classic: sx,sy,sz=.62,.48,.66
        if style=="Air": sx,sy,sz=.724,.59,.622
        if style=="Sport": sx,sy,sz=.64,.62,.70
        stone((0,0,0),(sx,sy,sz),ceramic,p,(0,-side*8,0),.88 if not classic else 1)
        if seal:
            rod((-side*.43,0,-.12),(-side*.80,0,-.12),.27,seam,p,bevel=.055)
            oval((-side*.755,0,-.12),(.34,.437,.425),pearl,p,(0,side*12,0))
            oval((-side*1.044,0,-.12),(.06,.218,.21),graphite,p)
        else:
            oval((-side*(sx-.029),0,.065),(.052,.262,.33),dark,p,(0,side*6,0))
        vent=.27 if not classic else .17
        oval((side*.017,-sy+.018,.116), (vent,.041,.097), dark,p,(0,-side*19,0))
        oval((side*.08,sy-.014,.046),(.153,.03,.088),seam,p)
        if style in ("Air","Sport"):
            oval((side*.26,-sy+.048,-.17),(.095,.044,.055),graphite,p,(0,0,side*18))
        if style in ("Bud","Seal","Sport"):
            oval((0,0,sz-.014),(.22,.12,.031),graphite,p,(0,-side*7,0))
        for i in range(3):
            oval((side*.30,-radius-.009,end+.24+i*.081),(.025,.021,.027),mint if i==2 else ash,p)
    scene.camera.data.ortho_scale=4.64 if seal else 4.52 if classic else 4.21

def headset(style):
    slim=style=="Cushion"
    for y in (-.19,.19):
        tube([(-1.49,y,-.2),(-1.43,y,.95),(-.88,y,1.62),(0,y,1.83),(.88,y,1.62),(1.43,y,.95),(1.49,y,-.2)],.093 if not slim else .12,silver)
    for y in (-.115,0,.115):
        tube([(-1.36,y,1.02),(-.87,y,1.52),(0,y,1.73),(.87,y,1.52),(1.36,y,1.02)],.135,fabric)
    for side in (-1,1):
        p=empty("Cup",root,(1.33*side,0,-.75))
        p.rotation_euler=(0,math.radians(13*side),math.radians(-side*23))
        rod((0,0,.74),(0,0,1.28),.095,silver,p)
        if slim:
            oval((0,0,0),(.44,.86,.935),graphite,p)
        else:
            stone((0,0,0),(.455,.91,1.01),silver,p,e=.64)
        stone((-side*.38,0,0),(.226,.86,.966),seam,p,e=.72)
        stone((-side*.525,0,0),(.25,.847,.936),fabric,p,e=.72)
        stone((-side*.735,0,0),(.049,.494,.61),dark,p,e=.69)
        rod((side*.19,.42,.81),(side*.19,.42,1.05),.145,silver,p,bevel=.035)
        for i in [-1,0,1]:
            oval((side*.441,i*.137,.07),(.031,.048,.064), mint if i==0 else graphite,p)
        oval((0,-.905,-.15),(.115,.027,.03),graphite,p)
    scene.camera.data.ortho_scale=4.55

def quietcomfort():
    """Silver over-ear headphones. Cup coordinates run outwards along X."""
    import bmesh

    satin = mat("Satin aluminium", (.54, .55, .57), .34, .62, .08)
    shell = mat("Pearl silver", (.56, .57, .59), .38, .46, .08)
    rim = mat("Polished edge", (.66, .68, .71), .22, .88, .15)
    trim = mat("Recess", (.035, .038, .049), .41, .45, .04)
    leather = mat("Dove grey leather", (.47, .465, .45), .54, .01, .04)
    suede = mat("Inner headband", (.24, .235, .23), .87, 0, 0)
    ink = mat("Smoked foil", (.15, .155, .17), .36, .58, .02)
    knit = mat("Acoustic lining", (.039, .042, .051), .81, 0, 0)
    stitch = mat("Piping", (.285, .28, .28), .61, 0, .03)

    def loft(name, rings, material, parent, closed=False):
        n, m = len(rings[0]), len(rings)
        faces = []
        for j in range(m if closed else m - 1):
            for i in range(n):
                a, b = j * n, ((j + 1) % m) * n
                h = (i + 1) % n
                faces.append((a+i, a+h, b+h, b+i))
        if not closed:
            faces.extend([tuple(reversed(range(n))), tuple(range((m-1)*n, m*n))])
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata([point for ring in rings for point in ring], [], faces)
        bm = bmesh.new()
        bm.from_mesh(mesh)
        bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))
        bm.to_mesh(mesh)
        bm.free()
        for poly in mesh.polygons:
            poly.use_smooth = len(poly.vertices) == 4
        obj = bpy.data.objects.new(name, mesh)
        scene.collection.objects.link(obj)
        return finish(obj, material, parent)

    def soft(x, e=.43):
        return math.copysign(abs(x)**e, x)

    section = [2*pi*i/32 for i in range(32)]

    def band(name, start, end, thick, wide, offset, material):
        count = max(3, int(abs(end-start)*.9))
        rings = []
        for j in range(count+1):
            a = math.radians(start + (end-start)*j/count)
            edge = min(1, j/3, (count-j)/3)
            ring = []
            for t in section:
                r = offset + thick * soft(math.cos(t)) * (.82+.18*edge)
                x = (1.464+r) * math.sin(a)
                y = .145 - .14*math.cos(a) + wide * soft(math.sin(t))
                z = .34 + (1.48+r) * math.cos(a)
                ring.append((x, y, z))
            rings.append(ring)
        loft(name, rings, material, root)

    band("Padded crown", -55, 55, .112, .292, .0, leather)
    band("Suede strip", -54.8, 54.8, .079, .262, -.115, suede)
    for edge in (-1, 1):
        tube([((1.464-.068)*math.sin(t), .145-.14*math.cos(t)+edge*.282,
               .34+(1.48-.068)*math.cos(t)) for t in
              [math.radians(deg) for deg in range(-54,55,9)]], .007, stitch)
        for title, start, end, radius, width, material in [
            ("Band stop", 54.9, 55.7, .114, .29, trim),
            ("End cap", 55.5, 61.6, .114, .29, satin),
            ("Slider shadow", 61.5, 62.4, .093, .275, trim),
            ("Telescoping guide", 62, 70, .078, .239, rim),
            ("Adjuster", 68, 88, .099, .263, shell),
            ("Pivot seam", 87.9, 88.7, .091, .252, trim),
            ("Hinge", 88.6, 96, .097, .258, satin)]:
            band(title, edge*start, edge*end, radius, width, 0, material)

    for side in (-1, 1):
        p = empty("Left earpiece" if side < 0 else "Right earpiece", root, (1.197*side, 0, -.855))
        p.rotation_euler = (math.radians(-8), math.radians(side*12), math.radians(-side*6))

        def pos(x, y, z):
            return (side*x, y, z)

        def oval_shell(name, profile, material):
            rings = []
            for x, width, height in profile:
                rings.append([pos(x, width*math.sin(t)*(1+.038*math.cos(t)), height*math.cos(t))
                              for t in (2*pi*i/96 for i in range(96))])
            loft(name, rings, material, p)

        oval_shell("Driver housing", [
            (-.184,.60,.78), (-.16,.67,.87), (-.13,.697,.916), (-.07,.716,.937),
            (.15,.716,.937), (.216,.71,.93), (.25,.696,.913), (.27,.678,.896)], shell)
        oval_shell("Pad retainer", [(-.188,.685,.899), (-.155,.695,.909)], trim)
        oval_shell("Polished rim", [(.246,.696,.913),(.258,.695,.914),(.269,.686,.905)], rim)
        oval_shell("Isolation gap", [(.267,.682,.899),(.286,.681,.897),(.293,.665,.879)], trim)
        oval_shell("Ear cup face", [
            (.288,.661,.871),(.305,.664,.875),(.325,.653,.863),(.347,.625,.834),
            (.371,.555,.731),(.395,.419,.549),(.406,.245,.322),(.41,.055,.072)], satin)
        oval_shell("Inner mesh", [(-.256,.478,.647),(-.215,.475,.635)], knit)

        # A continuous, open ear pad. Creases are strongest at its outer seam.
        rings = []
        for j in range(36):
            t = 2*pi*j/36
            ring = []
            for i in range(320):
                a = 2*pi*i/320
                pleat = (.5+.5*math.sin(58*a+1.6*math.sin(7*a)+.45*math.cos(14*a)))**4
                fold = .022*pleat*(.5+.5*math.cos(t))**2
                x = -.365 + .215*soft(math.sin(t),.82) - fold*.7
                y = (.551+.178*soft(math.cos(t),.82)-fold)*math.sin(a)
                z = (.735+.196*soft(math.cos(t),.82)-fold)*math.cos(a)
                ring.append(pos(x,y,z))
            rings.append(ring)
        loft("Pleated ear cushion", rings, leather, p, closed=True)
        tube([pos(-.277,.705*math.sin(a),.907*math.cos(a))
              for a in [i*pi/18 for i in range(37)]], .008, stitch, p)

        # The frame wraps over the cup and terminates at the two pivot pins.
        rings = []
        for i in range(85):
            a = math.radians(-99+198*i/84)
            width = .107+.077*math.exp(-(a/.5)**2)
            rings.append([pos(.06+width*soft(math.cos(t)),
                (.767+.047*soft(math.sin(t)))*math.sin(a),
                (1.003+.053*soft(math.sin(t)))*math.cos(a)) for t in section])
        loft("Swivel yoke", rings, satin, p)
        stone(pos(.058, -.035, 1.058), (.108,.256,.163), shell, p, e=.34)
        rod(pos(.055, -.034, 1.12), pos(.055, -.034, 1.23), .087, trim, p)
        for sign in (-1,1):
            rod(pos(.06,sign*.699,-.133),pos(.06,sign*.779,-.133),.090,trim,p)
            rod(pos(.06,sign*.752,-.133),pos(.06,sign*.811,-.133),.074,rim,p)

        def lettering(label, offset, size, outer, material):
            data = bpy.data.curves.new("Lettering", "FONT")
            data.body = label
            data.align_x = "CENTER"
            data.align_y = "CENTER"
            data.size = size
            data.shear = .35 if outer else 0
            data.offset = .009 if outer else 0
            data.extrude = .001
            ob = bpy.data.objects.new("Inlay",data)
            scene.collection.objects.link(ob)
            ob.location = offset
            ob.scale = (1.18 if outer else 1, .81 if outer else 1, 1)
            finish(ob,material,p,(90,0,90*side*(1 if outer else -1)))

        lettering("BOSE",pos(.411,0,-.026),.191,True,ink)
        lettering("L" if side<0 else "R",pos(-.258,0,.015),.58,False,ash)

        # Recessed microphone, audio jack and the side-specific controls.
        oval(pos(.36,-.497*side,.14),(.027,.016,.045),trim,p)
        if side > 0:
            stone(pos(.393,0,.42),(.012,.149,.052),ink,p,e=.74)
            rod(pos(.39,.03,.42),pos(.418,.03,.42),.072,rim,p,bevel=.009)
            rod(pos(.414,.03,.42),pos(.421,.03,.42),.043,ink,p,bevel=.003)
            oval(pos(.415,-.103,.42),(.009,.009,.011),mint,p)
            for a in range(3):
                for b in range(5):
                    y,z = .466+.036*a,.153+.036*b
                    radius = math.hypot(y/.664, z/.875)
                    x = .371 - (radius-.84)*.235
                    oval(pos(x,y,z),(.012,.009,.009),trim,p)
            for n in (-1,0,1):
                a = .40+.185*n
                stone(pos(.043,-.697*math.cos(a),-.96*math.sin(a)),(.065,.052,.077),
                      trim,p,(math.degrees(a),0,0),e=.59)
                stone(pos(.043,-.722*math.cos(a),-.969*math.sin(a)),(.051,.039,.064),
                      rim,p,(math.degrees(a),0,0),e=.63)
        else:
            stone(pos(.03,-.597,-.54),(.084,.085,.235),trim,p,(32,0,0),e=.58)
            stone(pos(.03,-.61,-.55),(.071,.077,.21),satin,p,(32,0,0),e=.56)
            rod(pos(.02,-.202,-.832),pos(.02,-.222,-.94),.052,trim,p,bevel=.009)
    scene.render.resolution_x = scene.render.resolution_y = 448
    scene.cycles.samples = 28
    scene.cycles.use_denoising = True
    scene.camera.data.ortho_scale = 4.65
    scene.camera.location = (0,-9,1.94)
    scene.camera.rotation_euler = (-v(scene.camera.location)).to_track_quat("-Z","Y").to_euler()

def speakers(style):
    for i in ([-1,1] if style=="Stereo" else [0]):
        p=empty("Speaker", root,(i*1.035,i*.15,-.12))
        yscale=.88 if i else 1.52
        high=1.19 if style=="Mini" else 1.3 if i else 1.65
        stone((0,0,0),(yscale,yscale,high),fabric,p,e=.85 if style=="Mini" else .54)
        r=yscale*.73
        z=high*.994
        rod((0,0,z-.19),(0,0,z+.06),r,graphite,p,bevel=.12)
        for k in range(3):
            oval(((k-1)*.3*yscale,0,z+.05),(.185*yscale,.22*yscale,.045),(mint,ceramic,mint)[k],p)
    scene.camera.location=(0,-9,3.4)
    scene.camera.rotation_euler = (-v(scene.camera.location)).to_track_quat("-Z", "Y").to_euler()

def display(style):
    laptop=style=="Laptop"
    p=empty("Display",root,(0,0,.11))
    stone((0,0,0),(1.89,.079,1.19),silver,p,e=.21)
    stone((0,-.062,0),(1.83,.05,1.13),graphite,p,e=.21)
    stone((0,-.097,0),(1.696,.039,1),seam,p,e=.21)
    for i in range(3):
        stone(((i-1)*.34,-.15,0),(.10,.018,[.24,.48,.32][i]),mint,p)
    if laptop:
        p.location.y=.54
        stone((0,-1.02,-1.22),(1.95,1.095,.096),silver,p,e=.26)
        stone((0,-.765,-1.16),(1.71,.571,.063),graphite,p,e=.26)
    else:
        stone((0,.2,-1.27),(.31,.16,.46),ash,p,e=.21)
        stone((0,0,-1.73),(.77,.5,.104),silver,p,e=.35)
    scene.camera.data.ortho_scale=5.48 if laptop else 4.65

for style in kinds:
    setup()
    if style == "QC35II": quietcomfort()
    elif style in ("Band","Cushion"): headset(style)
    elif style in ("Mini","Stereo","Pod"): speakers(style)
    elif style in ("Monitor","Laptop"):display(style)
    else:buds(style)
    target=out/style
    target.mkdir(parents=True,exist_ok=True)
    for frame in range(1 if proof else frames):
        theta = 2*pi*frame/frames
        start = -37 if style == "QC35II" else 12
        root.rotation_euler = (math.radians(5)*math.sin(theta), math.radians(-3)*math.cos(theta), theta+math.radians(start))
        root.location.z = .045*math.sin(2*theta)
        path=target/("%03d.png"%frame)
        if path.is_file() and not proof:continue
        scene.render.filepath=str(path)
        bpy.ops.render.render(write_still=True)
        if frame%24==0:print("Device",style,frame,flush=True)
