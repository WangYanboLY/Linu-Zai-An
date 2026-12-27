using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Xml;

namespace AgentPet;

/// <summary>任务里的 pending_answer：主行又在跑或等处理时，上一条还没读的回答。</summary>
[DataContract]
sealed class PendingAnswer
{
    [DataMember(Name = "revision")]
    public string? Revision { get; set; }

    [DataMember(Name = "at")]
    public string? At { get; set; }
}

/// <summary>把 pending_answer 补成单独一条 answers，并统一它的读取、可见性、刷新签名和通知键。</summary>
static class PendingAnswers
{
    // 投影行都挂这个空标记；从 JSON 读出的行不会是同一个对象，两者因此分得清。
    static readonly PendingAnswer Mark = new();

    // 版号或时刻缺了、或者不是字符串的 pending_answer。读成 XML 后，type 属性记着原来的 JSON 类型；
    // 序列化器自己会把数字也当文字收下，所以要在它之前挑出来。
    const string Broken = "root/tasks/item/pending_answer[not(revision/@type='string' and at/@type='string')]";

    /// <summary>
    /// 代替 TaskStore.Reload 里那一次 Storage.Read。缺文件、读错和旧格式都与原来一样，
    /// 只是 pending_answer 形状不对时丢掉它自己，不连累主行。
    /// </summary>
    public static TaskSnapshot? Read(string? path)
    {
        if (path is null || !File.Exists(path)) return null;
        var json = ReadJson(path);
        foreach (var broken in json.SelectNodes(Broken).Cast<XmlNode>().ToList())
        {
            broken.ParentNode.RemoveChild(broken);
        }
        var settings = new DataContractJsonSerializerSettings { UseSimpleDictionaryFormat = true };
        var serializer = new DataContractJsonSerializer(typeof(TaskSnapshot), settings);
        return (TaskSnapshot?)serializer.ReadObject(new XmlNodeReader(json));
    }

    /// <summary>原始任务在前，投影接在后面。不改传入的列表和任务；已接过投影的列表原样返回。</summary>
    public static IReadOnlyList<AgentTask> Project(IReadOnlyList<AgentTask> tasks)
    {
        if (tasks.Any(IsProjection)) return tasks;
        var result = new List<AgentTask>(tasks);
        foreach (var task in tasks)
        {
            if (AnswerOf(task) is { } answer) result.Add(answer);
        }
        return result;
    }

    /// <summary>是否还该显示。投影只看读没读，不管主行处理过没有；其余任务照旧。</summary>
    public static bool Unread(AgentTask task, Handled handled, ReadAnswers read) =>
        !read.Contains(task) && (IsProjection(task) || !handled.Contains(task.Id));

    /// <summary>未读投影的 id、版号和时刻，接在 Dashboard.Signature() 后面。</summary>
    public static string Signature(IReadOnlyList<AgentTask> tasks, ReadAnswers read) =>
        string.Join("\n", Project(tasks)
            .Where(task => IsProjection(task) && !read.Contains(task))
            .Select(task => $"{task.Id}\t{task.AnswerRevision}\t{task.UpdatedAt}"));

    /// <summary>
    /// 通知去重键。有版号的回答自成一类，只认 id 和版号，嵌套与常规同键；
    /// 其余仍是 id、版号加 reason，所以没写 reason 的 attention 也不会和同版回答撞键。
    /// </summary>
    public static string NoticeKey(AgentTask task) =>
        task.Lane == "answers" && !string.IsNullOrEmpty(task.AnswerRevision)
            ? $"answers\n{task.Id}\n{task.AnswerRevision}"
            : $"{task.Id}\n{task.AnswerRevision}\n{task.Reason}";

    // 用序列化器自己的 JSON 读取器，读成对应的 XML：键是元素名，数组项叫 item。
    static XmlDocument ReadJson(string path)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = JsonReaderWriterFactory.CreateJsonReader(stream, XmlDictionaryReaderQuotas.Max);
            var json = new XmlDocument { PreserveWhitespace = true };
            json.Load(reader);
            return json;
        }
        catch (XmlException error)
        {
            // 原读法遇到坏 JSON 抛的是 SerializationException，Reload 只认它。
            throw new SerializationException("任务文件不是合法 JSON", error);
        }
    }

    static bool IsProjection(AgentTask task) => ReferenceEquals(task.PendingAnswer, Mark);

    static AgentTask? AnswerOf(AgentTask task)
    {
        if (task.Lane is not ("running" or "attention")) return null;
        if (task.PendingAnswer is not { Revision: { } revision, At: { } at }) return null;
        if (string.IsNullOrWhiteSpace(revision) || !IsTime(at)) return null;

        // Reason、Completed、Total 属于主行，不带过来。
        return new AgentTask
        {
            Id = task.Id,
            Source = task.Source,
            FamilyId = task.FamilyId,
            Family = task.Family,
            TopicLabel = task.TopicLabel,
            Title = task.Title,
            Url = task.Url,
            Lane = "answers",
            Status = "idle",
            AnswerRevision = revision,
            UpdatedAt = at,
            PendingAnswer = Mark,
        };
    }

    // 和 updated_at 一样用 ISO 8601；小数秒可有可无。
    static bool IsTime(string text) => DateTimeOffset.TryParseExact(
        text, "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK", CultureInfo.InvariantCulture, DateTimeStyles.None, out _);
}
