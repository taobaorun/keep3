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
    kinds = ["Stem", "Bud", "Air", "Seal", "Sport", "Band", "Cushion", "Pod", "Mini", "Stereo", "Monitor", "Laptop"]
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
    if style in ("Band","Cushion"): headset(style)
    elif style in ("Mini","Stereo","Pod"): speakers(style)
    elif style in ("Monitor","Laptop"):display(style)
    else:buds(style)
    target=out/style
    target.mkdir(parents=True,exist_ok=True)
    for frame in range(1 if proof else frames):
        theta = 2*pi*frame/frames
        root.rotation_euler = (math.radians(5)*math.sin(theta), math.radians(-3)*math.cos(theta), theta+math.radians(12))
        root.location.z = .045*math.sin(2*theta)
        path=target/("%03d.png"%frame)
        if path.is_file() and not proof:continue
        scene.render.filepath=str(path)
        bpy.ops.render.render(write_still=True)
        if frame%24==0:print("Device",style,frame,flush=True)
