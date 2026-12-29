# Render every step-th frame of a saved animated scene with Cycles on the CPU.
#   blender -b --factory-startup scene.blend --python-exit-code 1 --python render_frames.py -- outdir first step last [samples] [WxH]
# Writes outdir/f0001.png ... Lines starting with TIMING are safe to show in public logs.
import bpy, sys, os, time

a = sys.argv[sys.argv.index('--') + 1:]
out, first, step, last = a[0], int(a[1]), int(a[2]), int(a[3])
samples = int(a[4]) if len(a) > 4 else 64
w, h = (int(x) for x in (a[5] if len(a) > 5 else '1920x1080').split('x'))

sc = bpy.context.scene
sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = w, h, 100
sc.render.image_settings.file_format = 'PNG'
sc.render.engine = 'CYCLES'
sc.render.use_persistent_data = True  # keep textures and BVH loaded between frames
sc.cycles.device = 'CPU'
sc.cycles.samples = samples
sc.cycles.use_denoising = True
sc.cycles.denoiser = 'OPENIMAGEDENOISE'
sc.cycles.denoising_use_gpu = False

for f in range(first, last + 1, step):
    sc.frame_set(f)
    sc.render.filepath = os.path.join(out, f'f{f:04d}.png')
    t = time.time()
    bpy.ops.render.render(write_still=True)
    print(f'TIMING frame={f} seconds={time.time() - t:.1f} res={w}x{h} samples={samples}', flush=True)
