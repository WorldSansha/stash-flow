from pathlib import Path
import torch

from .IFNet_HDv3 import IFNet


class RIFEModel:
    """Wrapper around Practical-RIFE v4.6 IFNet for real-time FP16 CUDA inference."""

    def __init__(self, weights_path: Path | None = None, fp16: bool = True) -> None:
        self.device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
        self.fp16 = fp16 and self.device.type == "cuda"
        self.version = 4.6
        if self.device.type == "cuda":
            torch.backends.cudnn.enabled = True
            torch.backends.cudnn.benchmark = True

        self.flownet = IFNet()

        if weights_path is None:
            weights_path = Path(__file__).resolve().parent / "train_log" / "flownet.pkl"
        if not weights_path.exists():
            raise FileNotFoundError(f"RIFE weights not found: {weights_path}")

        state = torch.load(weights_path, map_location="cpu", weights_only=True)
        cleaned = {k.replace("module.", ""): v for k, v in state.items()}
        self.flownet.load_state_dict(cleaned, strict=False)
        self.flownet.eval().to(self.device)
        if self.fp16:
            self.flownet.half()

    @torch.inference_mode()
    def inference(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float = 0.5,
        scale: float = 1.0,
    ) -> torch.Tensor:
        imgs = torch.cat((img0, img1), 1)
        scale_list = [8 / scale, 4 / scale, 2 / scale, 1 / scale]
        # Release earlier 4K warps and flow fields as soon as the next block
        # consumes them. All four estimation stages still run on every pair.
        return self.flownet(imgs, timestep, scale_list, final_only=True)

    @torch.inference_mode()
    def warmup(self, height: int = 256, width: int = 256) -> None:
        if self.device.type != "cuda":
            return
        dtype = torch.float16 if self.fp16 else torch.float32
        dummy = torch.zeros((1, 3, height, width), device=self.device, dtype=dtype)
        _ = self.inference(dummy, dummy, timestep=0.5, scale=1.0)
        torch.cuda.synchronize()
