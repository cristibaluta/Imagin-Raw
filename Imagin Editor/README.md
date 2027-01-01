# Imagin Editor: how the editing pipeline works

## The short answers

| Question | Answer |
|---|---|
| Do the steps always run in the same order? | Yes. The order is fixed in `RenderEngine.render`. The order in which you move sliders doesn't matter. |
| Is only the current slider applied? | No. Every frame is built with **all** current settings, starting from the decoded RAW. Edits never stack on an earlier preview. Results that haven't changed are reused (see [Caching](#caching)). |
| Do steps at their default value run? | Mostly not. They are skipped (see the table below). The base curve is always applied. |
| When do looks apply? | A look is spread over several steps: its sliders add to yours, its curves follow yours, and its color table comes last. |
| When do presets apply? | A preset is not a step. It changes your settings once, and the next render uses them. |

## From slider to screen

```
slider / preset
   → EditorModel changes the settings and schedules a render
   → RenderRecipe = your settings + the look + the look's color table
   → RenderEngine runs the pipeline below
   → CGImage (Display P3) → preview
```

Nothing is written to disk while you edit. **Done** writes only the changed `crs:` properties to the `.xmp` sidecar. The RAW file is never modified.

## JPEGs

A JPEG enters the same pipeline with these differences:

- `JPEGSource` replaces step 1: upright, scaled, and converted to linear by Core Image.
- There is no base curve (step 3). The camera's tone curve is already in the file.
- Temperature and Tint are relative (-100 to 100) and applied with `CITemperatureAndTint`.
- Edits are kept in memory only. No sidecar is read or written, because `name.xmp` belongs to the RAW of a RAW + JPEG pair.

Not done yet: saving, a highlight shoulder for positive Exposure, tuning Highlights and Shadows for JPEGs, and skipping looks made only for RAW.

## The pipeline, in order

| # | Step | Sliders | Technology | Skipped when |
|---|---|---|---|---|
| 1 | RAW decode, flat and linear | Exposure, Temperature, Tint | `CIRAWFilter`, then `CIExposureAdjust` for Exposure | cached decode still valid |
| 2 | Local tone | Highlights, Shadows (Light section) | our Metal compute kernels | both are 0 and no mask is ticked |
| 3 | Base curve | none | `CIColorCurves` | JPEG |
| 4 | Tone curves | Blacks, Whites, Contrast, Curve section, point curves | `CIColorCurves` | the combined curve changes nothing |
| 5 | Vibrance | Vibrance | `CIVibrance` | 0 |
| 6 | Saturation | Saturation | `CIColorControls` | 0 |
| 7 | Look color table | look amount | `CIColorCubeWithColorSpace` | no table, or amount 0 |
| 8 | Mask overlay | the two checkboxes | `CIColorMatrix`, `CIBlendWithRedMask` | not ticked |

The order matters. For example, Contrast (step 4) acts on the result of Shadows (step 2), not on the original tones.

### 1. RAW decode

When a photo opens, the decoder is set to give **flat, linear data with highlight headroom**: Apple's contrast boost, shadow bias, local tone map and gamut mapping are turned off, and extended dynamic range is on. This keeps detail that the default rendering would crush or clip.

White balance is applied inside the decoder. Exposure is a gain on the linear result.

### 2. Local tone (Highlights and Shadows)

A local Laplacian filter. It is described in detail in [The Metal filter](#the-metal-filter). Both sliders are handled in one pass.

### 3. Base curve

Flat data looks dull, so this step puts Apple's default look back. When the photo opens, `BaseCurve` renders it twice at 512 px (default and flat) and builds the curve that gives the flat version the same brightness distribution as the default one. The curve is measured once per photo.

### 4. Tone curves

All curve controls are combined into **one** lookup curve of 1024 samples per channel, in this order:

1. Blacks
2. Whites
3. Contrast
4. Your parametric curve (the Curve section)
5. Your point curve, then your red, green and blue curves
6. The look's curves, blended by the look's amount

Note that **Curve → Highlights / Shadows** are different from **Light → Highlights / Shadows**. The Curve ones are plain global curves in this step. The Light ones are the local filter in step 2.

### 5 to 7. Color

Vibrance, then saturation, then the look's 3D color table (LUT).

### 8. Mask overlay

The mask is computed in step 2 but drawn last, so later steps don't change its color. Shadows show in blue, Highlights in red.

A mask shows how far a full slider move *would* change each pixel, so it works while the slider is at 0. Shadows is probed at +100 unless the slider is negative, and Highlights at -100 unless it is positive.

## Caching

| Kept in GPU memory | Redone when this changes |
|---|---|
| Decoded RAW, at preview size and at full resolution | photo, Temperature, Tint, render size |
| Highlights and Shadows result (latest only) | anything above, Highlights, Shadows, mask checkboxes |

So dragging Contrast, Saturation or a curve reuses both, and dragging Highlights or Shadows reuses the decode. Steps 3 to 8 are rebuilt for every frame. Zoomed in, the preview and full-resolution renders replace each other's Highlights and Shadows result, so that step runs again.

Opening another photo clears the cache.

## Looks and presets

**Presets** are applied by `EditorModel.apply`. A normal preset sets the settings it contains (and its look, if it has one). A look preset replaces the current look. After that, the pipeline treats the values like any you set by hand.

**Looks** stay separate from your sliders and are mixed in at render time:

- **Slider values** (Exposure, Contrast, Highlights and so on) are multiplied by the look's amount and added to yours. The result is limited to -100...100, except Exposure. They apply in the same step as yours.
- **Curves** run after yours, in step 4.
- **Color table** runs in step 7.

**Original** (the `\` key) renders with no settings and no look. The decode and base curve still run.

Settings the editor can't render are kept in the sidecar and listed under **Not Rendered**.

## Metal

### What runs where

Metal is Apple's API for running work on the GPU. The app uses it in two ways:

- **Through Core Image.** Steps 1 and 3 to 8 are Apple's filters. Core Image builds a lazy recipe (`CIImage`) and only computes pixels when asked, combining steps where it can.
- **Directly.** Step 2 is our own code: compute kernels in `LocalTone.metal`, run by `LocalToneFilter.swift`.

Both use the same `MTLCommandQueue`, so their work runs in order.

Step 2 splits the Core Image recipe in two. The decoded image is rendered into a Metal texture, the kernels process it, and the result is wrapped as a `CIImage` again for the remaining steps.

### The objects involved

| Object | Role here |
|---|---|
| `MTLDevice` | the GPU |
| `MTLCommandQueue` | receives work, in order |
| `MTLCommandBuffer` | a batch of work. The filter submits one per brightness sample, so no single batch runs too long |
| `MTLComputeCommandEncoder` | writes kernel calls into a command buffer |
| `MTLComputePipelineState` | a compiled kernel, created once at startup |
| `MTLTexture` | image data in GPU memory (`.private`), reused while the size stays the same |

Textures: `rgba16Float` for color, `r32Float` for the brightness pyramids, `rgba8Unorm` for masks.

## The Metal filter

**Goal:** change the brightness of large regions while keeping edges and texture.

It works on brightness only, measured in **stops from middle grey** (`log2(Y / 0.18)`). Working in stops means a lifted region keeps its contrast. Color is restored at the end by scaling red, green and blue by the same factor.

A **Gaussian pyramid** is the image at half size, quarter size and so on. A **Laplacian pyramid** stores the detail lost between one size and the next. The pyramid stops when the short side is under 32 px.

| Kernel | What it does |
|---|---|
| `llLuminance` | color → brightness in stops |
| `llDownsample` | builds the next, half-size level |
| `llRemap` | makes a version of the image toned around one brightness: small differences (texture) are kept, larger ones (edges) follow the tone curve |
| `llAccumulate` | takes from that version the detail for pixels near that brightness |
| `llResidual` | applies the tone curve to the smallest level |
| `llCollapse` | rebuilds the image from small to large |
| `llApply` | applies the brightness change to the color image |
| `llMask` | turns the brightness change into a mask: none under 0.15 stops, solid from 0.8 |

`llRemap` and `llAccumulate` repeat for **19 brightness samples**, from -9 to +4.5 stops in steps of 0.75. This is the fast approximation by Aubry et al.

### The tone curve (`llTone`)

| Slider | At -100 | At +100 | Range |
|---|---|---|---|
| Shadows | 1.5 stops darker | 2.2 stops brighter | full below -5 stops, fading to nothing at middle grey |
| Highlights | 0.9 stops down per stop of brightness | 1 stop brighter | negative: starts a quarter stop under middle grey; positive: from -0.5 to +3 stops |

The final change per pixel is limited to ±4 stops.

## When a render happens

- A setting, look, checkbox or **Original** changes.
- Another photo opens, or the preview is resized past a 512 px step.
- You zoom in beyond what the current render can show.

Renders run one at a time, and the **latest wins**: changes made during a render are merged into the next one.

While a slider moves, frames are drafts with a 1280 px long edge. The preview-sized frame (about window size) follows after a pause of 0.15 s, and when zoomed in, a full-resolution one 0.4 s after that.

Exposure is applied as a gain on the cached linear image, so it doesn't decode the RAW again. Masks are reused while a slider keeps its direction.

To see timings, filter Xcode's console for the `render` category: each frame logs its size and the time spent decoding, in the tone filter and in total.

A mask needs one extra filter run when it is first shown, and again after Exposure, white balance or the render size changes.

## Known limits

- The results aren't calibrated against Camera Raw. Temperature and tint use Core Image's scale.
- The base curve matches brightness only, so colors can differ slightly from Apple's default rendering.
- There is no highlight reconstruction for clipped color channels.
- If the Metal filter fails during a render, that frame is shown without Highlights and Shadows, with no error message.

## Source files

| File | Contents |
|---|---|
| `model/EditorModel.swift` | settings, render scheduling, presets, saving |
| `render/RenderRecipe.swift` | combines your settings with the look |
| `render/RenderEngine.swift` | the pipeline order |
| `render/LocalTone.metal` | GPU kernels and the Highlights/Shadows curve |
| `render/LocalToneFilter.swift` | runs the kernels |
| `render/JPEGSource.swift` | JPEG input |
| `render/BaseCurve.swift` | Apple's default look |
| `render/ToneCurves.swift` | the combined tone curve |
| `render/LookCube.swift` | the look's color table |
| `screens/ZoomableImage.swift` | zoom, pinch and scroll |
