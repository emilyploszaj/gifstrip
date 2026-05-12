import std.array;
import std.algorithm;
import std.conv;
import std.file;
import std.math: abs;
import std.process;
import std.path;
import std.random: uniform;
import std.regex;
import std.stdio: writeln;
import std.string;
import imaged;

void main() {
	execute([
		"rm", "-rf", "out",
	]);
	mkdir("out");
	foreach (dir; dirEntries("in", SpanMode.breadth)) {
		string stripped = dir[3..$ - 4];
		process(stripped);
	}
}

void process(string name) {
	execute([
		"rm", "-rf", "stage",
	]);
	mkdir("stage");
	execute([
		"ffmpeg",
		"-y",
		"-i", "in/" ~ name ~ ".gif",
		"-vf", "fps=50",
		"stage/frame-%d.png"
	]);
	int i = 1;
	IMGError err;
	Image[] frames;
	while (true) {
		string path = "stage/frame-" ~ i.to!string ~ ".png";
		if (exists(path)) {
			frames ~= load(path, err);
			i++;
		} else {
			break;
		}
	}
	Image[] poses;
	Step[] steps;
	int[ubyte[]] frameNums;
	int uniqueFrames = 0;
	foreach (Image frame; frames) {
		if (frame.pixels() in frameNums) {
			steps ~= Step(Step.Type.FRAME, frameNums[frame.pixels()], 1);
		} else {
			frameNums[frame.pixels().to!(immutable ubyte[])] = uniqueFrames;
			steps ~= Step(Step.Type.FRAME, uniqueFrames++, 1);
			poses ~= frame;
		}
	}
	simplifySteps(steps);
	mkdir("out/" ~ name);
	write("out/" ~ name ~ "/anim.asm", toAnim(steps));
	stitchPoses(poses).write("out/" ~ name ~ "/front.png");
}

Image stitchPoses(Image[] poses) {
	Image img = new Img!(Px.R8G8B8A8)(poses[0].width, poses[0].height * poses.length.to!int);
	int yOff = 0;
	foreach (Image pose; poses) {
		img.drawImage(pose, 0, yOff);
		yOff += pose.height;
	}
	Pixel[] colors;
	for (int y = 0; y < img.height; y++) {
		it:
		for (int x = 0; x < img.width; x++) {
			Pixel p = img.getPixel(x, y);
			for (int i = 0; i < colors.length; i++) {
				if (p == colors[i]) {
					continue it;
				}
			}
			if (colors.length < 4) {
				colors ~= p;
			} else {
				Pixel best = colors[0];
				int bestDiff = 99_999_999;
				foreach (Pixel color; colors) {
					int diff = abs(color.r - p.r) + abs(color.g - p.g) + abs(color.b - p.b);
					if (diff < bestDiff) {
						bestDiff = diff;
						best = color;
					}
				}
				img.setPixel(x, y, best);
			}
		}
	}
	return img;
}

void drawImage(Image base, Image addition, int xOff, int yOff) {
	for (int x = 0; x < addition.width; x++) {
		for (int y = 0; y < addition.width; y++) {
			int rx = x + xOff;
			int ry = y + yOff;
			if (rx > base.width || rx < 0 || ry > base.height || ry < 0) {
				continue;
			}
			base.setPixel(rx, ry, addition.getPixel(x, y));
		}
	}
}

void simplifySteps(ref Step[] steps) {
	for (int i = 1; i < steps.length; i++) {
		Step p = steps[i - 1];
		Step c = steps[i];
		if (p.frame == c.frame) {
			steps = steps[0..i - 1] ~ Step(p.type, p.frame, p.amount + c.amount) ~ steps[i + 1..$];
			i--;
		}
	}
	smartUp(steps);
}

void smartUp(ref Step[] steps) {
	Repeat[] repeats;
	for (int size = steps.length.to!int / 2; size > 1; size--) {
		for (int start = 0; start < steps.length - size * 2; start++) {
			int reps = 1;
			for (int rep = start + size; ; rep += size) {
				if (steps.hasRepeat(start, rep, size)) {
					reps++;
				} else {
					break;
				}
			}
			if (reps > 1) {
				repeats ~= Repeat(start, size, reps);
			}
		}
	}
	if (repeats.length > 0) {
		Repeat[] ideal = pickIdeal(repeats);
		foreach (Repeat repeat; ideal) {
			int start = repeat.start;
			int end = repeat.start + repeat.size * repeat.repeats;
			steps = steps[0..start] ~ Step(Step.Type.REPEAT, 0, repeat.repeats - 1, steps[start..start + repeat.size]) ~ steps[end..$];
		}
	}
}

Repeat[] pickIdeal(Repeat[] candidates) {
	Repeat[] best = [];
	int bestScore = -1;

	foreach (Repeat[] opt; candidates.getCombinations()) {
		if (opt.validateRepeats()) {
			int score = getScore(opt);
			if (score > bestScore) {
				best = opt;
				bestScore = score;
			}
		}
	}
	return best.sort!((a, b) => a.start > b.start).array;
}

bool validateRepeats(Repeat[] repeats) {
	for (int i = 0; i < repeats.length; i++) {
		if (hasConflict(repeats[i + 1..$], repeats[i])) {
			return false;
		}
	}
	return true;
}

int getScore(Repeat[] repeats) {
	int score = 0;
	foreach (Repeat r; repeats) {
		score += r.size * r.repeats - 2;
	}
	return score;
}

bool hasConflict(Repeat[] candidates, Repeat repeat) {
	int start = repeat.start;
	int end = repeat.start + repeat.size * repeat.repeats;
	foreach (Repeat c; candidates) {
		int cs = c.start;
		int ce = c.start + c.size * c.repeats;
		if ((start >= cs && start < ce) || (cs >= start && cs < end)) {
			return true;
		}
	}
	return false;
}

bool hasRepeat(Step[] steps, int a, int b, int size) {
	for (int i = 0; i < size; i++) {
		if (a + i >= steps.length || b + i >= steps.length) {
			return false;
		}
		Step sa = steps[a + i];
		Step ba = steps[b + i];
		if (sa.type == ba.type && sa.frame == ba.frame && sa.amount == ba.amount) {
			continue;
		}
		return false;
	}
	return true;
}

T[][] getCombinations(T)(T[] arr) {
	T[][] opts;
	if (arr.length > 30) {
		throw new Exception("Too big!");
	}
	int cap = 1 << arr.length;
	for (int i = 0; i < cap; i++) {
		int v = i;
		T[] t;
		for (int j = 0; j < arr.length; j++) {
			if ((v & 1) == 1) {
				t ~= arr[j];
			}
			v >>= 1;
			if (v == 0) {
				break;
			}
		}
		opts ~= t;
	}
	return opts;
}

string toAnim(Step[] steps, bool trimmed = false) {
	string ret = "";
	foreach (Step step; steps) {
		ret ~= "\t";
		if (step.type == Step.Type.FRAME) {
			ret ~= "frame " ~ step.frame.to!string ~ ", " ~ step.amount.padNum(2);
		} else if (step.type == Step.Type.REPEAT) {
			int line = ret.count('\n').to!int + 1;
			ret ~= "setrepeat " ~ step.amount.to!string ~ "\n";
			ret ~= toAnim(step.children, true);
			ret ~= "\tdorepeat " ~ line.to!string;
		}
		ret ~= "\n";
	}
	if (!trimmed) {
		ret ~= "\tendanim\n";
	}
	return ret;
}

string padNum(int num, int amount) {
	string ret = num.to!string;
	while (ret.length < amount) {
		ret = "0" ~ ret;
	}
	return ret;
}

struct Repeat {
	int start;
	int size;
	int repeats;
}

struct Step {
	Type type;
	int frame;
	int amount;
	Step[] children = [];

	enum Type {
		FRAME,
		REPEAT,
	}
}
