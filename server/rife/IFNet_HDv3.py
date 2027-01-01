import torch
import torch.nn as nn
import torch.nn.functional as F

from .warplayer import warp


def conv(in_planes, out_planes, kernel_size=3, stride=1, padding=1, dilation=1):
    return nn.Sequential(
        nn.Conv2d(
            in_planes,
            out_planes,
            kernel_size=kernel_size,
            stride=stride,
            padding=padding,
            dilation=dilation,
            bias=True,
        ),
        nn.LeakyReLU(0.2, True),
    )


class ResConv(nn.Module):
    def __init__(self, c, dilation=1):
        super().__init__()
        self.conv = nn.Conv2d(c, c, 3, 1, dilation, dilation=dilation, groups=1)
        self.beta = nn.Parameter(torch.ones((1, c, 1, 1)), requires_grad=True)
        self.relu = nn.LeakyReLU(0.2, True)

    def forward(self, x):
        return self.relu(self.conv(x) * self.beta + x)


class IFBlock(nn.Module):
    def __init__(self, in_planes, c=64):
        super().__init__()
        self.conv0 = nn.Sequential(
            conv(in_planes, c // 2, 3, 2, 1),
            conv(c // 2, c, 3, 2, 1),
        )
        self.convblock = nn.Sequential(
            ResConv(c),
            ResConv(c),
            ResConv(c),
            ResConv(c),
            ResConv(c),
            ResConv(c),
            ResConv(c),
            ResConv(c),
        )
        self.lastconv = nn.Sequential(
            nn.ConvTranspose2d(c, 4 * 6, 4, 2, 1),
            nn.PixelShuffle(2),
        )

    def forward(self, x, flow=None, scale=1):
        if scale != 1:
            x = F.interpolate(x, scale_factor=1.0 / scale, mode="bilinear", align_corners=False)
        if flow is not None:
            if scale != 1:
                flow = F.interpolate(flow, scale_factor=1.0 / scale, mode="bilinear", align_corners=False) / scale
            x = torch.cat((x, flow), 1)
        feat = self.conv0(x)
        feat = self.convblock(feat)
        tmp = self.lastconv(feat)
        if scale != 1:
            tmp = F.interpolate(tmp, scale_factor=scale, mode="bilinear", align_corners=False)
        flow = tmp[:, :4] * scale
        mask = tmp[:, 4:5]
        return flow, mask


class IFNet(nn.Module):
    """Practical-RIFE v4.6 real-time inference network (4 IFBlocks)."""

    def __init__(self):
        super().__init__()
        self.block0 = IFBlock(7, c=192)
        self.block1 = IFBlock(8 + 4, c=128)
        self.block2 = IFBlock(8 + 4, c=96)
        self.block3 = IFBlock(8 + 4, c=64)

    def forward(self, x, timestep=0.5, scale_list=None, *, final_only=False):
        if scale_list is None:
            scale_list = [8, 4, 2, 1]
        channel = x.shape[1] // 2
        img0 = x[:, :channel]
        img1 = x[:, channel:]

        if not torch.is_tensor(timestep):
            timestep = torch.full(
                (img0.shape[0], 1, img0.shape[2], img0.shape[3]),
                float(timestep),
                device=img0.device,
                dtype=img0.dtype,
            )
        else:
            timestep = timestep.repeat(1, 1, img0.shape[2], img0.shape[3])

        flow_list = []
        merged = []
        warped_img0 = img0
        warped_img1 = img1
        flow = None
        mask = None
        blocks = [self.block0, self.block1, self.block2, self.block3]
        for i, block in enumerate(blocks):
            if flow is None:
                flow, mask = block(
                    torch.cat((img0[:, :3], img1[:, :3], timestep), 1),
                    None,
                    scale=scale_list[i],
                )
            else:
                f0, m0 = block(
                    torch.cat((warped_img0[:, :3], warped_img1[:, :3], timestep, mask), 1),
                    flow,
                    scale=scale_list[i],
                )
                flow = flow + f0
                mask = mask + m0
                del f0, m0
            if not final_only:
                flow_list.append(flow)
            warped_img0 = warp(img0, flow[:, :2])
            warped_img1 = warp(img1, flow[:, 2:4])
            if not final_only:
                merged.append((warped_img0, warped_img1))

        mask_out = torch.sigmoid(mask)
        result = warped_img0 * mask_out + warped_img1 * (1 - mask_out)
        if final_only:
            return result
        merged[3] = result
        return flow_list, mask_out, merged
