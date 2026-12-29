# Render the current frame of a saved scene on the CPU and time it.
#   blender -b --factory-startup scene.blend --python-exit-code 1 --python render_blend.py -- outdir engine [samples] [WxH]
# engine is cycles or eevee. Lines starting with TIMING are safe to show in public logs.
import bpy, sys, os, time

a = sys.argv[sys.argv.index('--') + 1:]
out, engine = a[0], a[1]
samples = int(a[2]) if len(a) > 2 else 64
w, h = (int(x) for x in (a[3] if len(a) > 3 else '1920x1080').split('x'))

sc = bpy.context.scene
sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = w, h, 100
sc.render.image_settings.file_format = 'PNG'
if engine == 'cycles':
    sc.render.engine = 'CYCLES'
    sc.cycles.device = 'CPU'
    sc.cycles.samples = samples
    sc.cycles.use_denoising = True
    sc.cycles.denoiser = 'OPENIMAGEDENOISE'
    sc.cycles.denoising_use_gpu = False
else:
    sc.render.engine = 'BLENDER_EEVEE'
    sc.eevee.taa_render_samples = samples

runs = 1 if engine == 'cycles' else 2  # EEVEE compiles shaders on the first frame
for i in range(runs):
    sc.render.filepath = os.path.join(out, f'{engine}_{i}.png')
    t = time.time()
    bpy.ops.render.render(write_still=True)
    print(f'TIMING engine={engine} frame={i} seconds={time.time() - t:.1f} res={w}x{h} samples={samples}', flush=True)

try:
    import resource  # Linux only
    print(f'TIMING engine={engine} peak_memory_gb={resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024 ** 2:.1f}')
except ImportError:
    pass
