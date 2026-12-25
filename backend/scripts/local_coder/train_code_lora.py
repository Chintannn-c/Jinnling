"""Optional GPU LoRA fine-tuning for Qwen3-1.7B (Apache 2.0).

Run on a CUDA GPU (e.g. free Colab/Kaggle T4), NOT on CPU:
    pip install transformers peft datasets accelerate torch
    python train_code_lora.py --train train.jsonl --val val.jsonl --out out_lora

Dataset JSONL schema (one JSON object per line):
    {"prompt": "...", "response": "..."}

Convert the saved adapter for llama-server (no merge required):
    python llama.cpp/convert_lora_to_gguf.py out_lora --outfile jinnling_code_lora.gguf
    llama-server.exe -m Qwen3-1.7B-Q4_K_M.gguf --lora jinnling_code_lora.gguf --port 8080 -c 2048 --threads 6
"""

from __future__ import annotations

import argparse

BASE_MODEL = "Qwen/Qwen3-1.7B"  # Apache 2.0


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--train", required=True, help="Path to train.jsonl")
    parser.add_argument("--val", required=True, help="Path to val.jsonl")
    parser.add_argument("--out", default="out_lora", help="Output dir for LoRA adapter")
    parser.add_argument("--base", default=BASE_MODEL)
    parser.add_argument(
        "--revision",
        required=True,
        help="Pinned Hugging Face commit SHA or tag (avoids unpinned Hub downloads)",
    )
    parser.add_argument("--epochs", type=int, default=2)
    parser.add_argument("--lr", type=float, default=2e-4)
    parser.add_argument("--max-len", type=int, default=1024)
    parser.add_argument("--rank", type=int, default=16)
    args = parser.parse_args()

    import torch
    from datasets import load_dataset
    from peft import LoraConfig, get_peft_model
    from transformers import (
        AutoModelForCausalLM,
        AutoTokenizer,
        DataCollatorForLanguageModeling,
        Trainer,
        TrainingArguments,
    )

    if not torch.cuda.is_available():
        raise SystemExit("CUDA GPU required for LoRA training. Run on Colab/Kaggle T4.")

    tok = AutoTokenizer.from_pretrained(args.base, revision=args.revision)
    if tok.pad_token is None:
        tok.pad_token = tok.eos_token

    # Loads local JSONL files only; no Hugging Face Hub download.
    ds = load_dataset(  # nosec B615
        "json", data_files={"train": args.train, "val": args.val}
    )

    def _fmt(batch):
        texts = [
            tok.apply_chat_template(
                [{"role": "user", "content": p}, {"role": "assistant", "content": r}],
                tokenize=False,
            )
            for p, r in zip(batch["prompt"], batch["response"])
        ]
        return tok(texts, truncation=True, max_length=args.max_len)

    ds = ds.map(_fmt, batched=True, remove_columns=ds["train"].column_names)

    model = AutoModelForCausalLM.from_pretrained(
        args.base,
        revision=args.revision,
        torch_dtype=torch.float16,
        device_map="auto",
    )
    model = get_peft_model(
        model,
        LoraConfig(
            r=args.rank,
            lora_alpha=args.rank * 2,
            lora_dropout=0.05,
            target_modules=["q_proj", "k_proj", "v_proj", "o_proj"],
            task_type="CAUSAL_LM",
        ),
    )

    trainer = Trainer(
        model=model,
        args=TrainingArguments(
            output_dir=f"{args.out}_ckpt",
            per_device_train_batch_size=4,
            gradient_accumulation_steps=4,
            learning_rate=args.lr,
            num_train_epochs=args.epochs,
            eval_strategy="epoch",
            save_strategy="epoch",
            load_best_model_at_end=True,
            fp16=True,
        ),
        train_dataset=ds["train"],
        eval_dataset=ds["val"],
        data_collator=DataCollatorForLanguageModeling(tok, mlm=False),
    )
    trainer.train()
    model.save_pretrained(args.out)
    tok.save_pretrained(args.out)
    print(f"Saved LoRA adapter to {args.out}")
    print(
        f"Next: python llama.cpp/convert_lora_to_gguf.py {args.out} "
        f"--outfile jinnling_code_lora.gguf"
    )


if __name__ == "__main__":
    main()
