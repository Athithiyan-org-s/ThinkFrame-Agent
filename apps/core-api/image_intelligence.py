"""Local image inspection, comparison and OCR. No implicit model downloads."""
import asyncio
import hashlib
import io
import os
import subprocess
from dataclasses import asdict, dataclass, field
from enum import StrEnum
from time import monotonic
from typing import Literal, Optional

from fastapi import HTTPException
from PIL import Image, ImageChops


class ImageFormat(StrEnum):
    png = "png"
    jpeg = "jpeg"
    jpg = "jpg"
    webp = "webp"
    bmp = "bmp"
    tiff = "tiff"
    gif = "gif"


class VisionTask(StrEnum):
    classification = "classification"
    detection = "detection"
    segmentation = "segmentation"
    ocr = "ocr"
    vqa = "vqa"  # visual question answering
    captioning = "captioning"
    document_understanding = "document_understanding"
    diagram_understanding = "diagram_understanding"
    scene_interpretation = "scene_interpretation"
    image_comparison = "image_comparison"
    visual_grounding = "visual_grounding"
    metadata_extraction = "metadata_extraction"


class GenerationTask(StrEnum):
    text_to_image = "text_to_image"
    image_to_image = "image_to_image"
    inpainting = "inpainting"
    outpainting = "outpainting"
    background_removal = "background_removal"
    super_resolution = "super_resolution"
    style_transfer = "style_transfer"


class ModelBackend(StrEnum):
    pillow = "pillow"
    transformers = "transformers"
    diffusers = "diffusers"
    llama_cpp = "llama.cpp"
    onnx = "onnx"
    clip = "clip"
    blip = "blip"
    paddleocr = "paddleocr"
    tesseract = "tesseract"
    detectron2 = "detectron2"
    sam = "sam"  # Segment Anything Model


class VisionModelCapability(StrEnum):
    image_comparison = "image_comparison"
    metadata_extraction = "metadata_extraction"
    image_classification = "image_classification"
    object_detection = "object_detection"
    instance_segmentation = "instance_segmentation"
    semantic_segmentation = "semantic_segmentation"
    ocr = "ocr"
    visual_question_answering = "visual_question_answering"
    image_captioning = "image_captioning"
    document_understanding = "document_understanding"
    diagram_understanding = "diagram_understanding"
    image_generation = "image_generation"
    inpainting = "inpainting"
    outpainting = "outpainting"
    background_removal = "background_removal"
    super_resolution = "super_resolution"
    style_transfer = "style_transfer"


@dataclass(frozen=True)
class VisionModelInfo:
    model_id: str
    alias: str
    backend: ModelBackend
    capabilities: list[VisionModelCapability]
    input_resolution: tuple[int, int] | None = None
    max_batch_size: int = 1
    requires_gpu: bool = False
    vram_required_mb: int = 0
    supports_batch: bool = False
    quantization: str | None = None


@dataclass(frozen=True)
class ImageAnalysisResult:
    task: VisionTask
    model_id: str
    model_alias: str
    results: dict
    processing_time_ms: int
    confidence: float | None = None
    provenance: dict = field(default_factory=dict)


@dataclass(frozen=True)
class OCRResult:
    text: str
    confidence: float
    bounding_boxes: list[dict] | None = None
    language: str | None = None
    page_count: int = 1


@dataclass(frozen=True)
class VQAResult:
    question: str
    answer: str
    confidence: float
    evidence: list[str] | None = None


@dataclass(frozen=True)
class CaptionResult:
    caption: str
    confidence: float
    alternative_captions: list[str] | None = None


@dataclass(frozen=True)
class GeneratedImage:
    image_id: str
    format: str
    width: int
    height: int
    size_bytes: int
    content_hash: str
    generation_time_ms: int
    model_id: str
    prompt: str
    seed: int | None = None


@dataclass(frozen=True)
class InpaintingResult:
    image_id: str
    format: str
    width: int
    height: int
    size_bytes: int
    content_hash: str
    mask_hash: str
    generation_time_ms: int
    model_id: str
    prompt: str


class VisionModelRegistry:
    """Registry of available vision models with capabilities and hardware requirements."""

    def __init__(self):
        self._models: dict[str, VisionModelInfo] = {}
        self._lock = asyncio.Lock()

    async def discover_models(self) -> list[VisionModelInfo]:
        models = {"pillow": VisionModelInfo("pillow", "Pillow", ModelBackend.pillow, [
            VisionModelCapability.metadata_extraction, VisionModelCapability.image_comparison])}
        try:
            languages = await asyncio.to_thread(subprocess.run, ["tesseract", "--list-langs"],
                                                capture_output=True, check=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            languages = None
        if languages and b"eng" in languages.stdout.splitlines():
            models["tesseract-ocr"] = VisionModelInfo("tesseract-ocr", "Tesseract English",
                ModelBackend.tesseract, [VisionModelCapability.ocr, VisionModelCapability.document_understanding])
        self._models = models
        return self.list_models()

    def get_model(self, model_id: str) -> Optional[VisionModelInfo]:
        return self._models.get(model_id)

    def list_models(self) -> list[VisionModelInfo]:
        return list(self._models.values())

    def get_compatible_models(
        self,
        capability: VisionModelCapability,
        cpu_only: bool = False,
    ) -> list[VisionModelInfo]:
        """Get models compatible with a given capability."""
        results = []
        for model in self._models.values():
            if capability not in model.capabilities:
                continue
            if cpu_only and model.requires_gpu:
                continue
            results.append(model)
        return results


class VisionProcessor:
    """Processes images for various vision tasks."""

    def __init__(self, model_registry: VisionModelRegistry):
        self._registry = model_registry
        self._lock = asyncio.Lock()

    async def analyze(
        self,
        image_data: bytes,
        task: VisionTask,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> ImageAnalysisResult:
        candidates = self._registry.get_compatible_models(task)
        model = next((item for item in candidates if model_id in (None, item.model_id)), None)
        if not model:
            raise HTTPException(404, "No installed backend for this task and model")
        started = monotonic()
        results, provenance = await asyncio.to_thread(_inspect, image_data, task, kwargs.get("reference_image"))
        return ImageAnalysisResult(task=task, model_id=model.model_id, model_alias=model.alias,
                                   results=results, confidence=results.get("confidence"),
                                   processing_time_ms=int((monotonic() - started) * 1000), provenance=provenance)


def _decode(data):
    if not isinstance(data, bytes) or not data:
        raise HTTPException(422, "Expected image bytes")
    if len(data) > 16 * 1024 * 1024:
        raise HTTPException(413, "Image exceeds 16 MiB")
    try:
        with Image.open(io.BytesIO(data), formats=["PNG", "JPEG", "WEBP", "GIF", "BMP", "TIFF"]) as source:
            if source.width * source.height > 12_000_000:
                raise HTTPException(413, "Image exceeds 12 megapixels")
            if getattr(source, "n_frames", 1) != 1:
                raise HTTPException(422, "Expected a single still image")
            metadata = dict(width=source.width, height=source.height, format=source.format.lower(),
                            mode=source.mode, size_bytes=len(data), content_hash=hashlib.sha256(data).hexdigest())
            return source.convert("RGBA"), metadata
    except (Image.DecompressionBombError, OSError, ValueError, SyntaxError) as exc:
        raise HTTPException(422, "Invalid or unsupported image") from exc


def _inspect(data, task, reference):
    image, metadata = _decode(data)
    provenance = {"content_hash": metadata["content_hash"]}
    if task == VisionTask.metadata_extraction:
        return metadata, provenance
    if task == VisionTask.image_comparison:
        other, info = _decode(reference)
        if image.size != other.size:
            raise HTTPException(422, "Pixel comparison requires equal dimensions")
        provenance["reference_hash"] = info["content_hash"]
        diff = ImageChops.difference(image, other)
        bounds = diff.getbbox(alpha_only=False)
        return dict(identical=bounds is None, changed_bounds=bounds), provenance
    # Re-encode pixels only. Tesseract never sees user-controlled filenames or metadata.
    canvas = Image.new("RGB", image.size, "white")
    canvas.paste(image, mask=image.getchannel("A"))
    png = io.BytesIO()
    canvas.save(png, format="PNG")
    try:
        output = subprocess.run(["tesseract", "stdin", "stdout", "-l", "eng", "tsv"],
                                input=png.getvalue(), capture_output=True, check=True, timeout=30,
                                env={**os.environ, "OMP_THREAD_LIMIT": "1"})
    except (OSError, subprocess.SubprocessError) as exc:
        raise HTTPException(503, "Local OCR unavailable") from exc
    boxes, lines = [], {}
    for row in output.stdout.decode().splitlines()[1:]:
        fields = row.split("\t", 11)
        if len(fields) != 12 or fields[0] != "5" or not fields[11].strip():
            continue
        left, top, width, height = map(int, fields[6:10])
        word = fields[11].strip()
        boxes.append(dict(text=word, left=left, top=top, width=width, height=height,
                          confidence=float(fields[10]) / 100))
        lines.setdefault(tuple(fields[1:5]), []).append(word)
    text = "\n".join(" ".join(words) for words in lines.values())
    confidence = sum(b["confidence"] for b in boxes) / max(1, len(boxes))
    result = asdict(OCRResult(text, confidence, boxes, "eng"))
    if task == VisionTask.document_understanding:
        result.update(metadata=metadata, line_count=len(lines))
    return result, provenance


class ImageGenerator:
    """Generates and edits images using diffusion models."""

    def __init__(self, model_registry: VisionModelRegistry):
        self._registry = model_registry
        self._lock = asyncio.Lock()

    async def generate(
        self,
        prompt: str,
        model_id: Optional[str] = None,
        width: int = 512,
        height: int = 512,
        steps: int = 20,
        guidance_scale: float = 7.5,
        seed: Optional[int] = None,
        negative_prompt: str = "",
        num_images: int = 1,
    ) -> list[GeneratedImage]:
        raise HTTPException(503, "No authorized local image synthesis backend configured")

    async def inpaint(
        self,
        image_data: bytes,
        mask_data: bytes,
        prompt: str,
        model_id: Optional[str] = None,
        width: int = 512,
        height: int = 512,
        steps: int = 20,
        guidance_scale: float = 7.5,
        seed: Optional[int] = None,
    ) -> InpaintingResult:
        raise HTTPException(503, "No authorized local image synthesis backend configured")

    async def outpaint(
        self,
        image_data: bytes,
        prompt: str,
        direction: Literal["left", "right", "up", "down", "all"],
        model_id: Optional[str] = None,
        steps: int = 20,
    ) -> GeneratedImage:
        raise HTTPException(503, "No authorized local image synthesis backend configured")

    async def remove_background(
        self,
        image_data: bytes,
        model_id: Optional[str] = None,
    ) -> bytes:
        raise HTTPException(503, "No authorized local image synthesis backend configured")

    async def super_resolution(
        self,
        image_data: bytes,
        scale: int = 2,
        model_id: Optional[str] = None,
    ) -> bytes:
        raise HTTPException(503, "No authorized local image synthesis backend configured")

class ImageMetadataExtractor:
    """Extracts metadata from images."""

    async def extract(
        self,
        image_data: bytes,
    ) -> dict:
        _, metadata = await asyncio.to_thread(_decode, image_data)
        return metadata


_vision_registry: VisionModelRegistry | None = None
_vision_processor: VisionProcessor | None = None
_image_generator: ImageGenerator | None = None
_metadata_extractor: ImageMetadataExtractor | None = None


async def get_vision_model_registry() -> VisionModelRegistry:
    global _vision_registry
    if _vision_registry is None:
        registry = VisionModelRegistry()
        await registry.discover_models()
        _vision_registry = registry
    return _vision_registry


async def get_vision_processor() -> VisionProcessor:
    global _vision_processor
    if _vision_processor is None:
        registry = await get_vision_model_registry()
        _vision_processor = VisionProcessor(registry)
    return _vision_processor


async def get_image_generator() -> ImageGenerator:
    global _image_generator
    if _image_generator is None:
        registry = await get_vision_model_registry()
        _image_generator = ImageGenerator(registry)
    return _image_generator


async def get_metadata_extractor() -> ImageMetadataExtractor:
    global _metadata_extractor
    if _metadata_extractor is None:
        _metadata_extractor = ImageMetadataExtractor()
    return _metadata_extractor


# FastAPI helper functions
async def analyze_image(
    image_data: bytes,
    task: VisionTask,
    model_id: Optional[str] = None,
    **kwargs,
) -> ImageAnalysisResult:
    processor = await get_vision_processor()
    return await processor.analyze(image_data, task, model_id, **kwargs)


async def perform_ocr(
    image_data: bytes,
    model_id: Optional[str] = None,
) -> OCRResult:
    processor = await get_vision_processor()
    return OCRResult(**(await processor.analyze(image_data, VisionTask.ocr, model_id)).results)


async def answer_visual_question(
    image_data: bytes,
    question: str,
    model_id: Optional[str] = None,
) -> VQAResult:
    processor = await get_vision_processor()
    return await processor.analyze(image_data, VisionTask.vqa, model_id, question=question)


async def generate_image_caption(
    image_data: bytes,
    model_id: Optional[str] = None,
) -> CaptionResult:
    processor = await get_vision_processor()
    return await processor.analyze(image_data, VisionTask.captioning, model_id)


async def understand_document(
    image_data: bytes,
    model_id: Optional[str] = None,
) -> dict:
    processor = await get_vision_processor()
    return (await processor.analyze(image_data, VisionTask.document_understanding, model_id)).results


async def understand_diagram(
    image_data: bytes,
    model_id: Optional[str] = None,
) -> dict:
    processor = await get_vision_processor()
    return await processor.analyze(image_data, VisionTask.diagram_understanding, model_id)


async def generate_image(
    prompt: str,
    model_id: Optional[str] = None,
    width: int = 512,
    height: int = 512,
    steps: int = 20,
    guidance_scale: float = 7.5,
    seed: Optional[int] = None,
    negative_prompt: str = "",
    num_images: int = 1,
) -> list[GeneratedImage]:
    generator = await get_image_generator()
    return await generator.generate(
        prompt=prompt, model_id=model_id, width=width, height=height,
        steps=steps, guidance_scale=guidance_scale, seed=seed,
        negative_prompt=negative_prompt, num_images=num_images
    )


async def inpaint_image(
    image_data: bytes,
    mask_data: bytes,
    prompt: str,
    model_id: Optional[str] = None,
    width: int = 512,
    height: int = 512,
    steps: int = 20,
    guidance_scale: float = 7.5,
    seed: Optional[int] = None,
) -> InpaintingResult:
    generator = await get_image_generator()
    return await generator.inpaint(
        image_data=image_data, mask_data=mask_data, prompt=prompt,
        model_id=model_id, width=width, height=height, steps=steps,
        guidance_scale=guidance_scale, seed=seed
    )


async def outpaint_image(
    image_data: bytes,
    prompt: str,
    direction: Literal["left", "right", "up", "down", "all"],
    model_id: Optional[str] = None,
    steps: int = 20,
) -> GeneratedImage:
    generator = await get_image_generator()
    return await generator.outpaint(
        image_data=image_data, prompt=prompt, direction=direction,
        model_id=model_id, steps=steps
    )


async def remove_background(
    image_data: bytes,
    model_id: Optional[str] = None,
) -> bytes:
    generator = await get_image_generator()
    return await generator.remove_background(image_data, model_id)


async def super_resolution(
    image_data: bytes,
    scale: int = 2,
    model_id: Optional[str] = None,
) -> bytes:
    generator = await get_image_generator()
    return await generator.super_resolution(image_data, scale, model_id)


async def extract_image_metadata(
    image_data: bytes,
) -> dict:
    extractor = await get_metadata_extractor()
    return await extractor.extract(image_data)


async def discover_vision_models() -> list[VisionModelInfo]:
    registry = await get_vision_model_registry()
    return registry.list_models()


async def get_compatible_vision_models(
    capability: VisionModelCapability,
    cpu_only: bool = False,
) -> list[VisionModelInfo]:
    registry = await get_vision_model_registry()
    return registry.get_compatible_models(capability, cpu_only)