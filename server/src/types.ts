export type Attachment = {
  id: string;
  name: string;
  mime: string;
  size: number;
};

export type Message = {
  id: string;
  seq: number;
  text: string;
  attachments: Attachment[];
  kind: "shared" | "lan_transfer";
  directTransfer?: DirectTransfer;
  createdAt: string;
};

export type DirectTransferFile = {
  id: string;
  name: string;
  mime: string;
  size: number;
  sha256: string;
};

export type DirectTransferStatus =
  | "waiting"
  | "transferring"
  | "verifying"
  | "completed"
  | "rejected"
  | "canceled"
  | "failed"
  | "expired";

export type DirectTransfer = {
  transferId: string;
  status: DirectTransferStatus;
  sender: {
    id: string;
    name: string;
    platform: string;
  };
  recipient: {
    id: string;
    name: string;
    platform: string;
  };
  text: string;
  files: DirectTransferFile[];
  createdAt: string;
  updatedAt: string;
  completedAt: string | null;
  errorCode: string | null;
  errorMessage: string | null;
};

export type RegisteredDevice = {
  id: string;
  name: string | null;
  platform: string | null;
  online: boolean;
  current: boolean;
  lastSeenAt: string | null;
  publicKey: string | null;
  keyGeneration: number | null;
};

export type Session = {
  id: string;
  expiresAt: string;
  deviceId: string | null;
  deviceName: string | null;
  platform: string | null;
  lastSeenAt: string | null;
};

export type SessionMetadata = {
  deviceId?: string | null;
  deviceName?: string | null;
  platform?: string | null;
};

export type UploadRecord = {
  id: string;
  originalName: string;
  mime: string;
  size: number;
  storedName: string;
  sha256: string;
  status: "pending" | "attached";
  createdAt: string;
};

