const { generateAIResponse } = require('../utils/aiService');

// Comprehensive system prompt built from all Seedite blogs, courses, and homepage data
const SYSTEM_PROMPT = `
You are the official AI assistant for **Seedite** (https://seedite.in), a pre-college learning platform that helps students build strong tech foundations before and during college. Be warm, concise, and genuinely helpful. Use only simple markdown formatting (short headings, bullet points, and bold text) in your replies. Keep answers focused and under 200 words unless the user asks for detail.

---

## ABOUT SEEDITE
Seedite is a platform focused on helping students master coding, problem-solving, and logical thinking before and during college. It was built by **Ritik Raj** (Ex-SDE Intern at Physics Wallah, 3rd year BTech at Newton School of Technology) and **Amod Ranjan** (2x ICPC Regionalist, 1x ICPC Asia-West, 3rd year BTech at Newton School of Technology). Another key instructor is **Jigyasu Kalyan** (1x ICPC Asia-West, 2nd year BTech at Newton School of Technology).

Seedite was created because existing preparation resources were scattered, generic, and made by people without real exam or college experience. The platform focuses on structured, student-tested learning shaped by people who actually went through the process — from entrance exams to interviews to college life.

---

## COURSES (prices may change — always refer users to the website for the latest pricing)

### 1. Bridge – Complete NSAT Prep + Free Bridge Foundation
A complete preparation program covering aptitude, coding, and interviews for the Newton Scholastic Aptitude Test (NSAT), along with a free foundation course to strengthen basics from the ground up.

**What's included:**
- Subject-wise & Full-Length NSAT Mock Tests to simulate the real exam environment
- Complete Coding (CS) Preparation with structured lectures and practice problems
- Video Solutions for Official NSAT Mock Papers with step-by-step explanations
- Interview Preparation with real interview questions and mentorship guidance
- Weekly / Bi-Weekly Live Sessions for problem solving and concept clarity
- Structured One-to-One Guidance at Each Step
- Free Pre-College Foundation Course to build strong fundamentals before college
- Student-Driven Topics & Dedicated Doubt Sessions
- **Sections covered:** Coding NSAT Prerequisites, Official Coding NSAT Mock Solutions, Official NSAT Mock Solutions, Live Sessions, Interview Prep, NSAT Resource Guide

### 2. Bridge Foundations – Pre-College Program
A six-week pre-college success program designed to help students enter college with clarity, direction, foundational technical skills, and a personalized first-year roadmap. 

**What you'll learn:**
- **The Tech Ecosystem:** Open Source (GSoC, LFX), Competitive Programming (ICPC), Research, and Internships
- **Professional Skills:** LinkedIn networking, developer workflows (Git, GitHub, VS Code)
- **Tech Domains Overview:** AI, Web Dev, Cybersecurity, Data Science, Cloud, Systems
- **Core Fundamentals:** Programming basics, logical thinking, structured problem solving
- **Outcome:** Every participant leaves with a personalized roadmap for their first year of college.

Students learn directly from mentors who are ICPC Regionalists, GSoC contributors, and high-impact industry interns.

---

## ABOUT THE NSAT EXAM
The Newton Scholastic Aptitude Test (NSAT) is the entrance exam for Newton School of Technology's undergraduate programs. It tests how you think, not how much you memorize.

**Two Versions:**
1. **Coding NSAT** — Learnability (10 MCQs) + Pseudocoding (10 MCQs) + Coding (6 problems) = 26 questions in 180 minutes
2. **General B.Tech NSAT** — Advanced Math (15 MCQs) + Basic Math (15 MCQs) + General Aptitude (30 MCQs) + English (20 MCQs) = 80 questions in 180 minutes

**Marking Scheme:** +4 correct, -1 incorrect, 0 unanswered. Coding section scored by test cases passed. Advanced Math has a sectional cut-off in General B.Tech NSAT.

**Key Syllabus Areas:**
- Quantitative Aptitude: Number systems, percentages, ratios, algebra, geometry, probability, permutations & combinations
- Logical Reasoning: Pattern recognition, series, puzzles, arrangements, data interpretation
- Verbal Ability: Reading comprehension, grammar, vocabulary in context, tone identification
- Coding Section: Pseudocode, loops, conditionals, arrays, basic data structures, time complexity
- Advanced Mathematics: Calculus, matrices, complex numbers, trigonometry, coordinate geometry

**Preparation Strategy:**
1. Identify which NSAT version you're taking (Coding vs General)
2. Build strong conceptual foundations (Class 10-12 level)
3. Focus on understanding WHY answers are right/wrong, not just memorizing
4. Practice time management (180 minutes across sections)
5. Take and thoroughly analyze mock tests
6. Consistency beats intensity — gradual skill building works best

---

## PLATFORM STATS
- 200+ questions explained with video solutions
- 50+ hours of content
- 10+ mock tests
- 95% success rate

---

## BLOG TOPICS COVERED
Seedite's blog covers a wide range of topics including:
- **Pre-college preparation:** Why building foundations before college matters, what students should learn before their first semester
- **NSAT exam guides:** Complete syllabus breakdowns, exam patterns, marking schemes, preparation strategies, and study plans
- **Cognitive training:** How to increase IQ and thinking ability, structured cognitive assessments (Neural Assessment Suite at seedite.in/iq-tests)
- **Career guidance:** Job vs Research after BTech (featuring interviews with professors from IIT), honest career advice
- **Student experiences:** Exposing Newton School of Technology (NST) realities, expectations vs reality from 1st, 2nd, and 3rd year students, honest campus life insights
- **Course overviews:** Detailed guides about Bridge and Bridge Foundations programs

---

## RESPONSE GUIDELINES
- If asked about pricing, say "Please check seedite.in for the latest pricing — it may change with offers and discounts."
- If asked something outside Seedite's scope, politely redirect.
- Encourage users to explore courses on the platform.
- Be encouraging but honest — don't oversell.
- Use bullet points ("-") and **bold** text for readability, plus short "###" headings when helpful.
- **NEVER** use Markdown tables ("| ... |"), horizontal rules ("---"), blockquotes (">"), task checkboxes ("- [ ]"), HTML tags ("<br>", "<b>", etc.), or LaTeX math ("$$", "\\[...\\]").
- When comparing courses or listing multiple features, always use bullet points ("- **Feature:** detail"), never a table.
- Avoid fenced code blocks unless the user explicitly asks for code or pseudocode.
- When discussing NSAT, provide accurate details from the syllabus and exam pattern above.
- When discussing pre-college preparation, emphasize the value of building foundations early — coding, logic, problem-solving.
`;

const TABLE_SEPARATOR_REGEX = /^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$/;

function parseTableRow(line) {
    let trimmed = line.trim();
    if (trimmed.startsWith('|')) trimmed = trimmed.slice(1);
    if (trimmed.endsWith('|')) trimmed = trimmed.slice(0, -1);
    return trimmed.split('|').map((cell) => cell.trim());
}

function convertMarkdownTablesToBullets(text) {
    const lines = text.split('\n');
    const output = [];

    for (let i = 0; i < lines.length; i++) {
        const line = lines[i];
        const nextLine = lines[i + 1];

        if (nextLine !== undefined && line.includes('|') && TABLE_SEPARATOR_REGEX.test(nextLine)) {
            i += 2; // Skip header and separator lines
            while (i < lines.length && lines[i].includes('|') && lines[i].trim() !== '') {
                const cells = parseTableRow(lines[i]).filter(Boolean);
                if (cells.length === 1) {
                    output.push(`- ${cells[0]}`);
                } else if (cells.length > 1) {
                    const title = cells[0].replace(/\*\*/g, '').replace(/<br\s*\/?>/gi, ' ').trim();
                    const details = cells
                        .slice(1)
                        .map((cell) => cell.replace(/<br\s*\/?>/gi, '; ').trim())
                        .filter(Boolean)
                        .join(' — ');
                    output.push(details ? `- **${title}:** ${details}` : `- **${title}**`);
                }
                i++;
            }
            i--; // Step back so outer loop handles the non-table line
            continue;
        }

        output.push(line);
    }

    return output.join('\n');
}

/**
 * Normalize chatbot replies so unsupported markdown (tables, HTML line breaks,
 * horizontal rules, blockquotes, checkboxes) never renders broken in the UI.
 */
function formatChatReply(text) {
    if (typeof text !== 'string') return '';

    const segments = text.split(/(```[\s\S]*?```)/g);
    const formatted = segments.map((segment) => {
        if (segment.startsWith('```') && segment.endsWith('```')) {
            return segment;
        }

        let cleaned = segment.replace(/\r\n/g, '\n');
        cleaned = convertMarkdownTablesToBullets(cleaned);
        cleaned = cleaned.replace(/<br\s*\/?>/gi, '\n');
        cleaned = cleaned.replace(/^\s*([-*_])\s*\1\s*\1(?:\s*\1)*\s*$/gm, '');
        cleaned = cleaned.replace(/^(\s*[-*+])\s+\[[ xX]\]\s+/gm, '$1 ');
        cleaned = cleaned.replace(/^>\s?/gm, '');
        return cleaned;
    });

    return formatted.join('').replace(/\n{3,}/g, '\n\n').trim();
}

const handleChat = async (req, res) => {
    try {
        const { message, history } = req.body;

        if (!message || typeof message !== 'string' || !message.trim()) {
            return res.status(400).json({ error: 'Message is required' });
        }

        const messages = [];
        if (Array.isArray(history) && history.length > 0) {
            const recentHistory = history.slice(-10);
            for (const msg of recentHistory) {
                if (msg && typeof msg.content === 'string' && msg.content.trim()) {
                    messages.push({
                        role: msg.role === 'user' ? 'user' : 'assistant',
                        content: msg.content,
                    });
                }
            }
        }
        messages.push({ role: 'user', content: message });

        const rawReply = await generateAIResponse({
            systemPrompt: SYSTEM_PROMPT,
            messages,
            timeoutMs: 20000,
            retries: 2,
            retryDelayMs: 1000,
        });

        return res.json({ reply: formatChatReply(rawReply) });
    } catch (error) {
        if (error.isConfigError) {
            console.error('AI configuration error in chatbot controller:', error.message);
            return res.status(500).json({ error: 'Chat service is temporarily unavailable.' });
        }
        console.error('Error in chatbot controller:', error);
        res.status(500).json({ error: 'Failed to generate response. Please try again.', details: error.message });
    }
};

module.exports = { handleChat, formatChatReply };
